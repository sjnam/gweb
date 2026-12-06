;;; gweb-mode.el --- Major mode for GWEB literate Go programs  -*- lexical-binding: t; -*-

;; This is free and unencumbered software released into the public domain.

;; URL: https://github.com/sjnam/gweb
;; Version: 0.1.0
;; Package-Requires: ((emacs "28.1"))
;; Keywords: languages, tex, literate programming

;;; Commentary:

;; A major mode for GWEB webs (.gw) and their change files (.ch):
;;
;; * Highlighting of the control codes, Go in every code part and in |...|
;;   spans, and light TeX in the commentary.
;; * M-. on a @<section name@> jumps to its definitions (all of them, when the
;;   name is defined in pieces; `prefix...' abbreviations resolve), and M-? lists
;;   every use.
;; * M-. on an identifier in a code part jumps to its Go definition, and M-?
;;   finds its references.  gtangle writes a `//line file.gw:N' directive for
;;   virtually every line of its output, so the tangled .go next to the web is a
;;   line-accurate source map back to it: the position is mapped to the .go,
;;   handed to `gopls definition' (or `gopls references') on the command line,
;;   and the answer mapped back -- into another web, if that is where the code
;;   came from.  No LSP client is needed.
;; * C-c C-d shows what gopls says about the identifier at point.
;; * C-c C-g visits the same place in the tangled .go, and back.
;; * Completion of section names (C-M-i, or as soon as you type `@<').
;; * Saving a web re-tangles it, when tangled output already exists.
;; * imenu lists the starred sections and the named code parts; M-q fills
;;   commentary and leaves code alone.

;;; Code:

(require 'xref)
(require 'cl-lib)
(require 'subr-x)
(require 'url-util)

(defgroup gweb nil
  "GWEB literate programming."
  :group 'languages
  :prefix "gweb-")

(defcustom gweb-gtangle-program "gtangle"
  "The gtangle executable."
  :type 'string)

(defcustom gweb-gopls-program "gopls"
  "The gopls executable, used for Go definitions and references."
  :type 'string)

(defcustom gweb-tangle-on-save t
  "Re-tangle a saved web whose tangled .go already exists.
A web is never tangled for the first time behind your back; use
\\[gweb-tangle] for that."
  :type 'boolean)

(defcustom gweb-complete-on-at-lt t
  "Offer section names as soon as `@<' is typed."
  :type 'boolean)

;;;; Faces

(defface gweb-star-face '((t :inherit font-lock-keyword-face :weight bold))
  "Face for starred section openers `@*'.")
(defface gweb-title-face '((t :inherit (bold font-lock-function-name-face)))
  "Face for the title of a starred section.")
(defface gweb-control-face '((t :inherit font-lock-preprocessor-face))
  "Face for control codes.")
(defface gweb-section-def-face '((t :inherit font-lock-function-name-face))
  "Face for the name of a section being defined, `@<name@>='.")
(defface gweb-section-ref-face '((t :inherit font-lock-constant-face))
  "Face for a reference to a named section, `@<name@>'.")
(defface gweb-index-face '((t :inherit font-lock-doc-face))
  "Face for index entries and other control texts.")
(defface gweb-tex-command-face '((t :inherit font-lock-builtin-face))
  "Face for TeX control sequences in the commentary.")
(defface gweb-math-face '((t :inherit font-lock-string-face))
  "Face for TeX math in the commentary.")

;;;; Syntax

(defvar gweb-mode-syntax-table
  (let ((st (make-syntax-table)))
    (dolist (c '(?\" ?\' ?` ?% ?$ ?\\ ?| ?@))
      (modify-syntax-entry c "." st))
    (modify-syntax-entry ?_ "_" st)
    st)
  "Syntax table for `gweb-mode'.
Strings and comments are found by font lock, not by the syntax
table, since the TeX commentary and the Go code read them differently.")

;;;; Section names

(defconst gweb--name-re "\\(?:[^@\n]\\|@@\\)*?"
  "The body of a section name.")

(defun gweb--canon (s)
  "Canonical form of section name S: blank runs collapse, ends trimmed."
  (replace-regexp-in-string "[ \t\n]+" " " (string-trim s)))

(defun gweb--spans (line)
  "Every @<...@> span in the string LINE.
Each is (NAME START END DEFP), 0-based character columns, END just
past the `@>'.  `@@' is a literal at-sign, inside a name and out; a
span followed by `=' (not `==') is a definition."
  (let ((i 0) (n (length line)) spans)
    (catch 'done
      (while (setq i (string-search "@" line i))
        (let ((c (and (< (1+ i) n) (aref line (1+ i)))))
          (cond
           ((eq c ?@) (setq i (+ i 2)))
           ((not (eq c ?<)) (setq i (1+ i)))
           (t
            (let ((j (+ i 2)) (name nil) closed)
              (while (and (< j n) (not closed))
                (if (and (eq (aref line j) ?@) (< (1+ j) n))
                    (pcase (aref line (1+ j))
                      (?@ (push ?@ name) (setq j (+ j 2)))
                      (?> (setq closed t))
                      (_ (push ?@ name) (setq j (1+ j))))
                  (push (aref line j) name)
                  (setq j (1+ j))))
              (unless closed (throw 'done nil))
              (let ((end (+ j 2)))
                (push (list (gweb--canon (concat (nreverse name))) i end
                            (string-match-p "\\`[ \t]*=\\(?:[^=]\\|\\'\\)"
                                            (substring line end)))
                      spans)
                (setq i end))))))))
    (nreverse spans)))

(defun gweb--index (text)
  "Index the section names in TEXT.
Returns (DEFS . FULL): DEFS an alist from name to the line numbers
defining it, FULL the list of unabbreviated names."
  (let ((defs nil) (full nil) (lnum 0))
    (dolist (line (split-string text "\n"))
      (setq lnum (1+ lnum))
      (when (string-search "@<" line)
        (dolist (s (gweb--spans line))
          (let ((name (car s)))
            (unless (string-suffix-p "..." name)
              (cl-pushnew name full :test #'equal))
            (when (nth 3 s)
              (let ((cell (assoc name defs)))
                (if cell (setcdr cell (cons lnum (cdr cell)))
                  (push (list name lnum) defs))))))))
    (cons defs (nreverse full))))

(defun gweb--resolve (name full)
  "Expand NAME, perhaps a `prefix...' abbreviation, using FULL.
An ambiguous or unmatched abbreviation resolves to nil."
  (if (not (string-suffix-p "..." name))
      name
    (let* ((prefix (string-trim-right (substring name 0 -3)))
           (m (cl-remove-if-not (lambda (n) (string-prefix-p prefix n)) full)))
      (and (= (length m) 1) (car m)))))

(defun gweb--def-lines (name index)
  "Sorted line numbers defining section NAME, per INDEX."
  (let ((canon (gweb--resolve name (cdr index))) (lines nil))
    (when canon
      (dolist (d (car index))
        (when (equal (gweb--resolve (car d) (cdr index)) canon)
          (setq lines (append (cdr d) lines)))))
    (sort lines #'<)))

(defun gweb--span-at-point ()
  "The @<...@> span (NAME START END DEFP) around point, or nil."
  (let ((col (- (point) (line-beginning-position))))
    (cl-find-if (lambda (s) (and (>= col (nth 1 s)) (< col (nth 2 s))))
                (gweb--spans (buffer-substring-no-properties
                              (line-beginning-position) (line-end-position))))))

(defun gweb--includes (text)
  "The files named by @i lines in TEXT."
  (let ((out nil) (start 0))
    (while (string-match "^[ \t]*@i[ \t]+\\(?:\"\\([^\"]+\\)\"\\|\\([^ \t\n]+\\)\\)"
                         text start)
      (push (or (match-string 1 text) (match-string 2 text)) out)
      (setq start (match-end 0)))
    (nreverse out)))

;;;; Code parts and commentary

(defconst gweb--code-start-re
  (concat "^[ \t]*\\(?:@[ \t]+\\)?@\\(?:[cp]\\(?:[ \t]\\|$\\)\\|[<(]"
          gweb--name-re "@>[ \t]*=\\)")
  "A line that starts a code part.")

(defconst gweb--boundary-re
  (concat "^[ \t]*@\\(?:[*]\\|[ \t]\\|$\\|[cp]\\(?:[ \t]\\|$\\)\\|[<(]"
          gweb--name-re "@>[ \t]*=\\)")
  "A line that starts a section or a code part.")

(defvar-local gweb--segments nil
  "Cached segments: each (BEG END CODEP SPANS).")
(defvar-local gweb--segments-tick nil)

(defun gweb--inline-spans (beg end)
  "The |...| spans between BEG and END, as (START . END) pairs."
  (let ((spans nil) open)
    (save-excursion
      (goto-char beg)
      (while (re-search-forward "\\(?:^\\|[^\\]\\)\\(|\\)" end t)
        (if open
            (progn (push (cons open (match-end 1)) spans) (setq open nil))
          (setq open (match-beginning 1)))
        (goto-char (match-end 1))))
    (when open (push (cons open end) spans))
    spans))

(defun gweb--segment (pos)
  "The segment around POS: (BEG END CODEP SPANS).
A segment runs from one section opener or code start to the next;
it is code if it begins a code part."
  (unless (eq gweb--segments-tick (buffer-chars-modified-tick))
    (setq gweb--segments nil
          gweb--segments-tick (buffer-chars-modified-tick)))
  (or (cl-find-if (lambda (s) (and (<= (nth 0 s) pos) (< pos (nth 1 s))))
                  gweb--segments)
      (save-excursion
        (save-match-data
          (goto-char pos)
          (end-of-line)
          (let* ((beg (if (re-search-backward gweb--boundary-re nil t)
                          (line-beginning-position)
                        (point-min)))
                 (codep (progn (goto-char beg) (looking-at gweb--code-start-re)))
                 (end (progn (forward-line 1)
                             (if (re-search-forward gweb--boundary-re nil t)
                                 (line-beginning-position)
                               (1+ (point-max)))))
                 (seg (list beg end codep
                            (unless codep (gweb--inline-spans beg (min end (point-max)))))))
            (push seg gweb--segments)
            seg)))))

(defun gweb--in-code-p (pos)
  "Is POS in a code part?"
  (nth 2 (gweb--segment pos)))

(defun gweb--in-inline-p (pos)
  "Is POS in a |...| span of the commentary?"
  (cl-some (lambda (s) (and (<= (car s) pos) (< pos (cdr s))))
           (nth 3 (gweb--segment pos))))

(defun gweb--go-p (pos)
  "Is POS in Go: a code part, or a |...| span?"
  (or (gweb--in-code-p pos) (gweb--in-inline-p pos)))

(defun gweb--tex-p (pos)
  "Is POS in TeX commentary?"
  (not (gweb--go-p pos)))

(defun gweb--matcher (re pred)
  "A font-lock matcher: the next match of RE whose start satisfies PRED."
  (lambda (limit)
    (let (found)
      (while (and (not found) (re-search-forward re limit t))
        (when (save-match-data (funcall pred (match-beginning 0)))
          (setq found t)))
      found)))

;;;; Font lock

(defconst gweb--go-keywords
  '("break" "case" "chan" "const" "continue" "default" "defer" "else"
    "fallthrough" "for" "func" "go" "goto" "if" "import" "interface" "map"
    "package" "range" "return" "select" "struct" "switch" "type" "var"))

(defconst gweb--go-types
  '("bool" "byte" "complex64" "complex128" "error" "float32" "float64" "int"
    "int8" "int16" "int32" "int64" "rune" "string" "uint" "uint8" "uint16"
    "uint32" "uint64" "uintptr" "any" "comparable"))

(defconst gweb--go-builtins
  '("append" "cap" "clear" "close" "complex" "copy" "delete" "imag" "len"
    "make" "max" "min" "new" "panic" "print" "println" "real" "recover"))

(defconst gweb--go-constants '("true" "false" "iota" "nil"))

(defvar gweb-font-lock-keywords
  `(;; Control codes, anywhere.
    ("@[\\^.:]\\(?:[^@\n]\\|@@\\)*?@>" 0 'gweb-index-face)
    ("@[t=q]\\(?:[^@\n]\\|@@\\)*?@>" 0 'gweb-index-face)
    ("@%.*$" 0 font-lock-comment-face)
    (,(concat "\\(@<" gweb--name-re "@>\\)[ \t]*=") 1 'gweb-section-def-face)
    (,(concat "\\(@(" gweb--name-re "@>\\)[ \t]*=") 1 'gweb-section-def-face)
    (,(concat "@<" gweb--name-re "@>") 0 'gweb-section-ref-face)
    ("^[ \t]*\\(@\\*+[0-9]*\\)[ \t]*\\([^.\n]*\\.\\)?"
     (1 'gweb-star-face) (2 'gweb-title-face nil t))
    ("^[ \t]*\\(@\\)\\(?:[ \t]\\|$\\)" 1 'gweb-control-face)
    ("^[ \t]*\\(?:@[ \t]+\\)?\\(@[cp]\\)\\(?:[ \t]\\|$\\)" 1 'gweb-control-face)
    ("^[ \t]*\\(@[dfs]\\)[ \t]" 1 'gweb-control-face)
    ("^[ \t]*\\(@i\\)[ \t]+\\(.*\\)$" (1 'gweb-control-face) (2 font-lock-string-face))
    ("^[ \t]*@[xyz][ \t]*$" 0 'gweb-control-face)
    ("@@" 0 'gweb-control-face)
    ("@[]&,/|#!+;[]" 0 'gweb-control-face)
    ;; Go: comments and literals, earliest first, each read within its line
    ;; (except raw strings), so a stray quote cannot run on.
    (,(gweb--matcher
       (concat "\\(//.*$\\)\\|\\(`[^`]*`\\)\\|\\(\"\\(?:\\\\.\\|[^\"\\\n]\\)*\"\\)"
               "\\|\\('\\(?:\\\\.\\|[^'\\\n]\\)*'\\)")
       #'gweb--go-p)
     (1 font-lock-comment-face nil t)
     (2 font-lock-string-face nil t)
     (3 font-lock-string-face nil t)
     (4 font-lock-string-face nil t))
    (,(gweb--matcher (regexp-opt gweb--go-keywords 'symbols) #'gweb--go-p)
     0 font-lock-keyword-face)
    (,(gweb--matcher (regexp-opt gweb--go-types 'symbols) #'gweb--go-p)
     0 font-lock-type-face)
    (,(gweb--matcher (regexp-opt gweb--go-constants 'symbols) #'gweb--go-p)
     0 font-lock-constant-face)
    (,(gweb--matcher (concat (regexp-opt gweb--go-builtins 'symbols) "[ \t]*(")
                     #'gweb--go-p)
     1 font-lock-builtin-face)
    (,(gweb--matcher "\\_<func[ \t]+\\(?:([^)\n]*)[ \t]*\\)?\\(\\(?:\\sw\\|\\s_\\)+\\)"
                     #'gweb--go-p)
     1 font-lock-function-name-face)
    (,(gweb--matcher "\\_<type[ \t]+\\(\\(?:\\sw\\|\\s_\\)+\\)" #'gweb--go-p)
     1 font-lock-type-face)
    ;; TeX, in the commentary.
    (,(gweb--matcher "\\(?:^\\|[^\\]\\)\\(%.*\\)$" #'gweb--tex-p)
     1 font-lock-comment-face)
    (,(gweb--matcher "\\\\\\(?:[a-zA-Z@]+\\|.\\)" #'gweb--tex-p)
     0 'gweb-tex-command-face)
    (,(gweb--matcher "\\(?:^\\|[^\\]\\)\\(\\$[^$\n]+\\$\\)" #'gweb--tex-p)
     1 'gweb-math-face))
  "Font-lock keywords for `gweb-mode'.")

;;;; The //line source map

(defvar gweb--origins-cache (make-hash-table :test #'equal)
  "Go file -> (MTIME . ORIGINS).")

(defun gweb--file-lines (file)
  "The lines of FILE, as a vector of strings."
  (with-temp-buffer
    (insert-file-contents file)
    (vconcat (split-string (buffer-string) "\n"))))

(defun gweb--origins (gofile)
  "The //line origins of GOFILE: a vector indexed by 1-based line.
Each element is (FILE . LINE) or nil; the result is nil when the file
has no directives.  Cached on the file's modification time."
  (let* ((mtime (file-attribute-modification-time (file-attributes gofile)))
         (hit (gethash gofile gweb--origins-cache)))
    (if (and hit (equal (car hit) mtime))
        (cdr hit)
      (let* ((lines (and mtime (gweb--file-lines gofile)))
             (origins nil))
        (when (and lines (cl-some (lambda (l) (string-prefix-p "//line " l)) lines))
          (setq origins (make-vector (1+ (length lines)) nil))
          (let ((cur nil))
            (dotimes (i (length lines))
              (let ((l (aref lines i)))
                (if (string-match "\\`//line \\(.+?\\):\\([0-9]+\\)\\(?::[0-9]+\\)?\\'" l)
                    (setq cur (cons (match-string 1 l)
                                    (string-to-number (match-string 2 l))))
                  (when cur
                    (aset origins (1+ i) (cons (car cur) (cdr cur)))
                    (setq cur (cons (car cur) (1+ (cdr cur))))))))))
        (puthash gofile (cons mtime origins) gweb--origins-cache)
        origins))))

(defun gweb--origin-matches (ofile godir wfile)
  "Does the //line path OFILE, in a .go in GODIR, name the web WFILE?"
  (or (equal (expand-file-name ofile godir) wfile)
      (equal (file-name-nondirectory ofile) (file-name-nondirectory wfile))))

(defun gweb--maps (wfile)
  "For the web WFILE, every .go beside it whose directives mention it.
Each is (GOFILE ORIGINS . TABLE), TABLE a hash from web line to the
list of .go lines it became."
  (let ((dir (file-name-directory wfile)) (out nil))
    (dolist (go (directory-files dir t "\\.go\\'"))
      (let ((origins (gweb--origins go)) (table (make-hash-table)))
        (when origins
          (dotimes (gl (length origins))
            (let ((o (aref origins gl)))
              (when (and o (gweb--origin-matches (car o) dir wfile))
                (puthash (cdr o) (append (gethash (cdr o) table) (list gl)) table))))
          (unless (zerop (hash-table-count table))
            (push (cons go (cons origins table)) out)))))
    (nreverse out)))

(defun gweb--origin-path (ofile godir)
  "The //line path OFILE, in a .go in GODIR, resolved to a real file."
  (cl-find-if #'file-readable-p
              (list (expand-file-name ofile godir)
                    (expand-file-name ofile)
                    (expand-file-name (file-name-nondirectory ofile) godir))))

;;;; Identifier occurrences
;; gofmt re-indents the tangled code, so columns differ between the .gw and the
;; .go: lines map exactly, and within a line the identifier is found by text,
;; matching the occurrence ordinal so `x = x + 1' resolves the right `x'.

(defun gweb--occurrences (text word)
  "0-based columns of WORD as a whole symbol in TEXT."
  (let ((re (concat "\\_<" (regexp-quote word) "\\_>")) (start 0) (cols nil))
    (with-syntax-table gweb-mode-syntax-table
      (while (string-match re text start)
        (push (match-beginning 0) cols)
        (setq start (match-end 0))))
    (nreverse cols)))

(defun gweb--occurrence-at (text word col)
  "Which occurrence of WORD in TEXT covers column COL, or nil."
  (cl-position-if (lambda (c) (and (>= col c) (<= col (+ c (length word)))))
                  (gweb--occurrences text word)))

(defun gweb--pick (text word n)
  "Column of the Nth occurrence of WORD in TEXT, clamped; nil if none."
  (let ((cols (gweb--occurrences text word)))
    (and cols (nth (max 0 (min (or n 0) (1- (length cols)))) cols))))

(defun gweb--byte-col (text col)
  "The 1-based byte column of character column COL in TEXT."
  (1+ (string-bytes (substring text 0 (min col (length text))))))

(defun gweb--char-col (text bytecol)
  "The 0-based character column of 1-based byte column BYTECOL in TEXT."
  (let ((bytes (encode-coding-string text 'utf-8)))
    (length (decode-coding-string
             (substring bytes 0 (min (1- bytecol) (length bytes))) 'utf-8))))

;;;; Forwarding to gopls

(defun gweb--to-go (word wcol)
  "Map WORD at column WCOL on the current line to (GOFILE LINE BYTECOL)."
  (let* ((wfile (buffer-file-name))
         (line (line-number-at-pos))
         (occ (gweb--occurrence-at
               (buffer-substring-no-properties (line-beginning-position)
                                               (line-end-position))
               word wcol)))
    (cl-some
     (lambda (m)
       (let ((lines (gweb--file-lines (car m))))
         (cl-some (lambda (gl)
                    (when (<= gl (length lines))
                      (let* ((text (aref lines (1- gl)))
                             (c (gweb--pick text word occ)))
                        (and c (list (car m) gl (gweb--byte-col text c))))))
                  (gethash line (cddr m)))))
     (and wfile (gweb--maps wfile)))))

(defun gweb--gopls (&rest args)
  "Run gopls with ARGS; its output, or signal its complaint."
  (with-temp-buffer
    (let ((status (apply #'call-process gweb-gopls-program nil t nil args)))
      (unless (eq status 0)
        (user-error "gopls: %s" (string-trim (buffer-string))))
      (buffer-string))))

(defun gweb--back (file line bytecol endcol)
  "Map a gopls position in FILE back to (FILE LINE COL), COL 0-based.
A place in a tangled .go becomes the place in its web; anything else
stays as it is.  ENDCOL is the byte column just past the identifier."
  (let* ((lines (and (string-suffix-p ".go" file) (file-readable-p file)
                     (gweb--file-lines file)))
         (gotext (and lines (<= line (length lines)) (aref lines (1- line))))
         (col (if gotext (gweb--char-col gotext bytecol) (1- bytecol)))
         (origins (and lines (gweb--origins file)))
         (o (and origins (< line (length origins)) (aref origins line)))
         (wfile (and o (gweb--origin-path (car o) (file-name-directory file)))))
    (if (not wfile)
        (list file line col)
      (let* ((word (substring gotext col (gweb--char-col gotext endcol)))
             (occ (gweb--occurrence-at gotext word col))
             (wlines (gweb--file-lines wfile))
             (wtext (and (<= (cdr o) (length wlines)) (aref wlines (1- (cdr o)))))
             (wcol (or (and wtext (gweb--pick wtext word occ)) 0)))
        (list wfile (cdr o) wcol)))))

(defun gweb--uri-file (uri)
  "The file named by a file: URI."
  (decode-coding-string
   (url-unhex-string (replace-regexp-in-string "\\`file://" "" uri)) 'utf-8))

(defun gweb--go-position (id)
  "The tangled .go position of identifier ID, or signal."
  (let ((pos (get-text-property 0 'gweb-pos id)))
    (save-excursion
      (goto-char pos)
      (or (gweb--to-go id (- pos (line-beginning-position)))
          (user-error "No tangled code for this line (save, or %s)"
                      (substitute-command-keys "\\[gweb-tangle]"))))))

(defun gweb--definition (id)
  "gopls's answer about identifier ID, decoded from JSON."
  (pcase-let ((`(,go ,line ,col) (gweb--go-position id)))
    (json-parse-string
     (gweb--gopls "definition" "-json" (format "%s:%d:%d" go line col))
     :object-type 'alist)))

;;;; xref

(defun gweb--xref-backend () 'gweb)

(cl-defmethod xref-backend-identifier-at-point ((_backend (eql gweb)))
  (let ((span (gweb--span-at-point)))
    (if span
        (propertize (car span) 'gweb-section t)
      (let ((bounds (bounds-of-thing-at-point 'symbol)))
        (when bounds
          (propertize (buffer-substring-no-properties (car bounds) (cdr bounds))
                      'gweb-pos (car bounds)))))))

(defun gweb--section-xrefs (name &optional all)
  "Xrefs to the definitions of section NAME; with ALL, to every use."
  (let* ((index (gweb--index (buffer-substring-no-properties (point-min) (point-max))))
         (canon (gweb--resolve name (cdr index)))
         (file (buffer-file-name))
         (out nil))
    (when canon
      (save-excursion
        (goto-char (point-min))
        (let ((lnum 1))
          (while (not (eobp))
            (let ((text (buffer-substring-no-properties
                         (line-beginning-position) (line-end-position))))
              (when (string-search "@<" text)
                (dolist (s (gweb--spans text))
                  (when (and (or all (nth 3 s))
                             (equal (gweb--resolve (car s) (cdr index)) canon))
                    (push (xref-make text
                                     (if file
                                         (xref-make-file-location file lnum (nth 1 s))
                                       (xref-make-buffer-location
                                        (current-buffer)
                                        (+ (line-beginning-position) (nth 1 s)))))
                          out)))))
            (forward-line 1)
            (setq lnum (1+ lnum))))))
    (nreverse out)))

(defun gweb--file-xref (file line col)
  "An xref to FILE at LINE and 0-based COL, summarized by its text."
  (let* ((lines (ignore-errors (gweb--file-lines file)))
         (text (if (and lines (<= line (length lines)))
                   (string-trim (aref lines (1- line)))
                 (file-name-nondirectory file))))
    (xref-make text (xref-make-file-location file line col))))

(cl-defmethod xref-backend-definitions ((_backend (eql gweb)) id)
  (if (get-text-property 0 'gweb-section id)
      (gweb--section-xrefs id)
    (when (get-text-property 0 'gweb-pos id)
      (let* ((ans (gweb--definition id))
             (span (alist-get 'span ans))
             (start (alist-get 'start span))
             (end (alist-get 'end span)))
        (pcase-let ((`(,file ,line ,col)
                     (gweb--back (gweb--uri-file (alist-get 'uri span))
                                 (alist-get 'line start) (alist-get 'column start)
                                 (alist-get 'column end))))
          (list (gweb--file-xref file line col)))))))

(cl-defmethod xref-backend-references ((_backend (eql gweb)) id)
  (if (get-text-property 0 'gweb-section id)
      (gweb--section-xrefs id t)
    (when (get-text-property 0 'gweb-pos id)
      (pcase-let ((`(,go ,line ,col) (gweb--go-position id))
                  (out nil))
        (dolist (l (split-string
                    (gweb--gopls "references" "-d" (format "%s:%d:%d" go line col))
                    "\n" t))
          (when (string-match "\\`\\(.*\\):\\([0-9]+\\):\\([0-9]+\\)-\\([0-9]+\\)\\'" l)
            (pcase-let ((`(,f ,ln ,c)
                         (gweb--back (match-string 1 l)
                                     (string-to-number (match-string 2 l))
                                     (string-to-number (match-string 3 l))
                                     (string-to-number (match-string 4 l)))))
              (push (gweb--file-xref f ln c) out))))
        (nreverse out)))))

(cl-defmethod xref-backend-identifier-completion-table ((_backend (eql gweb)))
  (cdr (gweb--index (buffer-substring-no-properties (point-min) (point-max)))))

;;;; Describing

(defun gweb-describe-at-point ()
  "Show what gopls says about the identifier at point.
On a section name, say where it is defined."
  (interactive)
  (let ((id (xref-backend-identifier-at-point 'gweb)))
    (cond
     ((null id) (user-error "Nothing here"))
     ((get-text-property 0 'gweb-section id) (message "%s" (gweb--eldoc-section)))
     (t (let ((desc (alist-get 'description (gweb--definition id))))
          (display-message-or-buffer (or desc "(no description)") "*gweb-doc*"))))))

(defun gweb--eldoc-section ()
  "Where the section name at point is defined, as a string; or nil."
  (let ((span (gweb--span-at-point)))
    (when span
      (let* ((index (gweb--index (buffer-substring-no-properties (point-min) (point-max))))
             (lines (gweb--def-lines (car span) index))
             (name (or (gweb--resolve (car span) (cdr index)) (car span))))
        (if lines
            (format "<%s> defined at line %s" name
                    (mapconcat #'number-to-string lines ", "))
          (format "<%s> has no definition in this file" name))))))

(defun gweb--eldoc (&rest _)
  "Eldoc: where the section name at point is defined."
  (gweb--eldoc-section))

;;;; Between the web and the tangled .go

;;;###autoload
(defun gweb-goto-go ()
  "Visit the same place in the tangled .go; in a tangled .go, go back."
  (interactive)
  (let ((file (or (buffer-file-name) (user-error "Not visiting a file"))))
    (if (string-suffix-p ".go" file)
        (let* ((origins (gweb--origins file))
               (line (line-number-at-pos))
               (o (and origins (< line (length origins)) (aref origins line)))
               (wfile (and o (gweb--origin-path (car o) (file-name-directory file)))))
          (unless o (user-error "This line came from no web"))
          (unless wfile (user-error "Cannot find %s" (car o)))
          (xref-push-marker-stack)
          (find-file wfile)
          (goto-char (point-min))
          (forward-line (1- (cdr o))))
      (let* ((bounds (bounds-of-thing-at-point 'symbol))
             (target
              (or (and bounds
                       (gweb--to-go (buffer-substring-no-properties (car bounds) (cdr bounds))
                                    (- (car bounds) (line-beginning-position))))
                  (cl-some (lambda (m)
                             (let ((gls (gethash (line-number-at-pos) (cddr m))))
                               (and gls (list (car m) (car gls) 1))))
                           (gweb--maps file)))))
        (unless target (user-error "No tangled code for this line"))
        (xref-push-marker-stack)
        (find-file (nth 0 target))
        (goto-char (point-min))
        (forward-line (1- (nth 1 target)))
        (let ((text (buffer-substring-no-properties (point) (line-end-position))))
          (forward-char (gweb--char-col text (nth 2 target))))))))

;;;; Completion of section names

(defun gweb--open-start (prefix)
  "Column just past an `@<' still open at the end of PREFIX, or nil."
  (let ((open nil) (i 0) (n (length prefix)))
    (while (< i n)
      (when (and (eq (aref prefix i) ?@) (< (1+ i) n))
        (pcase (aref prefix (1+ i))
          (?@ (setq i (1+ i)))
          (?< (setq open (+ i 2) i (1+ i)))
          (?> (setq open nil i (1+ i)))))
      (setq i (1+ i)))
    open))

(defun gweb--close-after (suffix)
  "Offset just past the `@>' closing the open name in SUFFIX, or nil."
  (let ((i 0) (n (length suffix)) (res nil))
    (while (and (< i (1- n)) (not res))
      (if (eq (aref suffix i) ?@)
          (pcase (aref suffix (1+ i))
            (?@ (setq i (+ i 2)))
            (?< (setq res 'none))
            (?> (setq res (+ i 2)))
            (_ (setq i (1+ i))))
        (setq i (1+ i))))
    (and (integerp res) res)))

(defun gweb--include-names (file depth seen)
  "Section names in FILE and the files it includes, as (NAME . FILE)."
  (unless (or (> depth 4) (member file (car seen)) (not (file-readable-p file)))
    (push file (car seen))
    (let ((text (with-temp-buffer (insert-file-contents file) (buffer-string))))
      (append (mapcar (lambda (n) (cons n (file-name-nondirectory file)))
                      (cdr (gweb--index text)))
              (mapcan (lambda (inc)
                        (gweb--include-names
                         (expand-file-name inc (file-name-directory file))
                         (1+ depth) seen))
                      (gweb--includes text))))))

(defun gweb-completion-at-point ()
  "Complete a section name after `@<'."
  (let* ((bol (line-beginning-position))
         (start (gweb--open-start (buffer-substring-no-properties bol (point)))))
    (when start
      (let* ((close (gweb--close-after
                     (buffer-substring-no-properties (point) (line-end-position))))
             (end (if close (+ (point) close) (point)))
             (text (buffer-substring-no-properties (point-min) (point-max)))
             (index (gweb--index text))
             (seen (list (list (buffer-file-name))))
             (info (make-hash-table :test #'equal))
             (cands nil))
        (dolist (n (cdr index))
          (let ((lines (gweb--def-lines n index)))
            (puthash n (if lines
                           (format " line %s" (mapconcat #'number-to-string lines ", "))
                         " not yet defined")
                     info)
            (push n cands)))
        (when (buffer-file-name)
          (dolist (inc (gweb--includes text))
            (dolist (p (gweb--include-names
                        (expand-file-name inc (file-name-directory (buffer-file-name)))
                        1 seen))
              (unless (gethash (car p) info)
                (puthash (car p) (concat " from " (cdr p)) info)
                (push (car p) cands)))))
        (let ((table (mapcar (lambda (n) (concat (string-replace "@" "@@" n) "@>"))
                             (nreverse cands))))
          (list (+ bol start) end table
                :annotation-function
                (lambda (c)
                  (gethash (string-replace "@@" "@" (string-remove-suffix "@>" c))
                           info))
                :exclusive 'no))))))

(defun gweb-electric-lt ()
  "Insert `<'; after an `@', offer section names."
  (interactive)
  (let ((ats (save-excursion (- (point) (progn (skip-chars-backward "@") (point))))))
    (self-insert-command 1 ?<)
    (when (and gweb-complete-on-at-lt (cl-oddp ats))
      (completion-at-point))))

;;;; Tangling

(defvar gweb--running nil "Webs being tangled now.")

(defun gweb--tangle-command (wfile maps)
  "The directory and argument to tangle WFILE with, keeping the form of
the //line paths in its existing output MAPS."
  (let ((dir (file-name-directory wfile))
        (o (and maps (cl-find-if
                      (lambda (o)
                        (and o (gweb--origin-matches
                                (car o) (file-name-directory wfile) wfile)))
                      (cadr (car maps))))))
    (cond
     ((and o (file-name-absolute-p (car o))) (cons "/" (car o)))
     ((and o (string-suffix-p (concat "/" (car o)) wfile))
      (cons (substring wfile 0 (- (length wfile) (length (car o))))
            (car o)))
     (t (cons dir (file-name-nondirectory wfile))))))

(defun gweb-tangle (&optional on-save)
  "Tangle the current web.
From `after-save-hook' (ON-SAVE non-nil) only a web whose tangled
output already exists is tangled, and only if `gweb-tangle-on-save'."
  (interactive)
  (let* ((wfile (buffer-file-name))
         (maps (and wfile (gweb--maps wfile))))
    (when (and wfile (string-match-p "\\.gw\\'" wfile)
               (or (not on-save) (and gweb-tangle-on-save maps))
               (not (member wfile gweb--running)))
      (pcase-let* ((`(,dir . ,arg) (gweb--tangle-command wfile maps))
                   (buf (get-buffer-create " *gweb-tangle*"))
                   (default-directory dir))
        (with-current-buffer buf (erase-buffer))
        (push wfile gweb--running)
        (make-process
         :name "gtangle" :buffer buf :noquery t
         :command (list gweb-gtangle-program arg)
         :sentinel
         (lambda (proc _event)
           (unless (process-live-p proc)
             (setq gweb--running (delete wfile gweb--running))
             (let ((out (with-current-buffer buf (buffer-string))))
               (cond
                ((/= (process-exit-status proc) 0)
                 (display-message-or-buffer
                  (format "gtangle failed (in %s):\n%s" dir out) "*gweb-tangle*"))
                ((string-match-p "warning" out)
                 (display-message-or-buffer out "*gweb-tangle*"))
                (t (message "gweb: tangled %s" (file-name-nondirectory wfile))))))))))))

(defun gweb--after-save ()
  "Re-tangle on save."
  (gweb-tangle t))

;;;; Filling

(defun gweb-fill-paragraph (&optional justify)
  "Fill the commentary paragraph at point; leave code alone.
JUSTIFY is passed on to `fill-paragraph'."
  (let ((seg (gweb--segment (point))))
    (unless (or (nth 2 seg) (gweb--in-inline-p (point)))
      (save-restriction
        (narrow-to-region (nth 0 seg) (min (nth 1 seg) (point-max)))
        (let ((fill-paragraph-function nil))
          (fill-paragraph justify))))
    t))

;;;; The mode

(defvar gweb-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-t") #'gweb-tangle)
    (define-key map (kbd "C-c C-g") #'gweb-goto-go)
    (define-key map (kbd "C-c C-d") #'gweb-describe-at-point)
    (define-key map "<" #'gweb-electric-lt)
    map)
  "Keymap for `gweb-mode'.")

;;;###autoload
(define-derived-mode gweb-mode prog-mode "GWEB"
  "Major mode for GWEB literate programs.

\\{gweb-mode-map}"
  (setq-local comment-start "@% ")
  (setq-local comment-end "")
  (setq-local comment-start-skip "@%+[ \t]*")
  (setq-local font-lock-defaults '(gweb-font-lock-keywords t))
  (setq-local font-lock-multiline t)
  (setq-local jit-lock-contextually t)
  (setq-local indent-tabs-mode t)
  (setq-local paragraph-start "\f\\|[ \t]*$\\|[ \t]*@[dfsi*xyz]")
  (setq-local paragraph-separate "[ \t\f]*$")
  (setq-local fill-paragraph-function #'gweb-fill-paragraph)
  (setq-local imenu-generic-expression
              `(("Code" ,(concat "^[ \t]*\\(?:@[ \t]+\\)?@<\\(" gweb--name-re "\\)@>[ \t]*=") 1)
                (nil "^[ \t]*@\\*+[0-9]*[ \t]*\\([^.\n]*\\)" 1)))
  (add-hook 'xref-backend-functions #'gweb--xref-backend nil t)
  (add-hook 'completion-at-point-functions #'gweb-completion-at-point nil t)
  (add-hook 'eldoc-documentation-functions #'gweb--eldoc nil t)
  (add-hook 'after-save-hook #'gweb--after-save nil t))

;;;###autoload
(defun gweb-web-p ()
  "Is the buffer being visited a GWEB web or change file?
True for a .gw, and for a .ch beside a .gw of the same name."
  (let ((file (buffer-file-name)))
    (and file
         (cond
          ((string-match-p "\\.gw\\'" file) t)
          ((string-match-p "\\.ch\\'" file)
           (file-exists-p (concat (file-name-sans-extension file) ".gw")))))))

;;;###autoload
(add-to-list 'magic-mode-alist '(gweb-web-p . gweb-mode))

(provide 'gweb-mode)
;;; gweb-mode.el ends here
