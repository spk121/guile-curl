;; -*- Mode: scheme; -*-

;;; Copyright (C) 2026 Michael L. Gran

;;; This program is free software: you can redistribute it and/or modify
;;; it under the terms of the GNU General Public License as published by
;;; the Free Software Foundation, either version 3 of the License, or
;;; (at your option) any later version.

;;; This program is distributed in the hope that it will be useful,
;;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;;; GNU General Public License for more details.

;;; You should have received a copy of the GNU General Public License
;;; along with this program.  If not, see <http://www.gnu.org/licenses/>.

;;; Tests of the request bodies curl sends: forms (mimepost and
;;; httppost) and POST data (postfields and copypostfields).  The echo
;;; server returns each request's body, so the tests compare exactly
;;; what curl sent.

(use-modules (srfi srfi-64)
             (rnrs bytevectors)
             (curl)
             (echo-server))

(test-begin "request-body")

(start-echo-server!)

;;; Forms (CURLOPT_MIMEPOST).  These began as regression tests for the
;;; old curl_formadd code (a form set on the wrong object, freed wrongly,
;;; fields dropped or missing their filename) and now check the same
;;; behaviour of the curl_mime implementation.

(test-group "mimepost"
  (let ((h (make-handle)))
    (curl-easy-setopt h 'mimepost '(("field" "value")))
    (let ((reply (curl-easy-perform h)))
      (test-assert "request is a POST" (contains? reply "POST\n"))
      (test-assert "form field name is sent"
        (contains? reply "name=\"field\""))
      (test-assert "form field value is sent"
        (contains? reply "\r\n\r\nvalue\r\n")))))

;;; Setting a form again must free the old one, and the form's names and
;;; data must be copied, not borrowed.

(test-group "mimepost replaced and copied"
  (let ((h (make-handle)))
    (curl-easy-setopt h 'mimepost '(("old1" "a") ("old2" "b") ("old3" "c")))
    (curl-easy-setopt h 'mimepost
                      (list (list "bin" (u8-list->bytevector '(65 0 66 0 67)))
                            (list "typed" "text" "text/plain")))
    ;; Collect, so that any buffer curl wrongly borrowed could be reused.
    (gc)
    (let ((reply (curl-easy-perform h)))
      (test-assert "only the newest form is sent"
        (and (contains? reply "name=\"bin\"")
             (not (contains? reply "name=\"old1\""))))
      (test-assert "binary contents with NUL bytes are sent intact"
        (contains? reply (string #\A #\nul #\B #\nul #\C)))
      (test-assert "content type is sent"
        (contains? reply "Content-Type: text/plain")))))

;;; A field with an empty value must be sent, not dropped, and a field
;;; that cannot be sent as given must raise an error.

(test-group "mimepost empty values and errors"
  (let ((h (make-handle)))
    (curl-easy-setopt h 'mimepost '(("empty" "") ("full" "x")))
    (test-assert "a field with an empty value is sent"
      (contains? (curl-easy-perform h)
                 "name=\"empty\"\r\n\r\n\r\n"))
    (test-equal "a field name containing NUL raises an error"
      'misc-error
      (catch #t
        (lambda ()
          (curl-easy-setopt h 'mimepost
                            (list (list (string #\a #\nul #\b) "x")))
          'no-error)
        (lambda (key . args) key)))))

;;; Every string in a field is checked, including the MIME type of a
;;; 4-element field.

(define (setopt-error-key h option value)
  (catch #t
    (lambda () (curl-easy-setopt h option value) 'no-error)
    (lambda (key . args) key)))

(test-group "mimepost validation"
  (let ((h (make-handle)))
    (test-equal "a MIME type containing NUL raises an error"
      'misc-error
      (setopt-error-key h 'mimepost
                        (list (list "f" "x" (string #\a #\nul) "f.txt"))))
    (test-equal "a filename containing NUL raises an error"
      'misc-error
      (setopt-error-key h 'mimepost
                        (list (list "f" "x" "text/plain" (string #\a #\nul)))))
    (test-assert "a non-string MIME type in a 4-element field is rejected"
      (not (eq? 'no-error
                (setopt-error-key h 'mimepost '(("f" "x" 42 "f.txt"))))))))

;;; 'httppost, removed in 1.0.0, is back in 1.0.1 as another name for
;;; 'mimepost, for programs written for earlier versions.  It must send
;;; exactly the same request.

(define (without-boundaries text)
  "Replace the random multipart boundary in TEXT, a reply from the echo
server, with a fixed string.  (Guile's regular expressions cannot be used,
since the text may contain NUL characters.)"
  (let* ((start (string-index text #\-))
         (boundary (substring text start (string-contains text "\r\n" start))))
    (let loop ((from 0) (parts '()))
      (let ((at (string-contains text boundary from)))
        (if at
            (loop (+ at (string-length boundary))
                  (cons* "--BOUNDARY" (substring text from at) parts))
            (string-concatenate-reverse (cons (substring text from) parts)))))))

(define (form-request option fields)
  "Send FIELDS with OPTION, and return what the server received, without
the boundaries."
  (let ((h (make-handle)))
    (curl-easy-setopt h option fields)
    (without-boundaries (curl-easy-perform h))))

(test-group "httppost"
  (let ((fields (list '("a" "1")
                      '("typed" "text" "text/plain")
                      '("empty" "")
                      (list "bin" (u8-list->bytevector '(0 1 255 0)))
                      '("upload" "data" "text/plain" "notes.txt"))))
    (test-assert "the request is a multipart POST"
      (string-prefix? "POST\n--BOUNDARY" (form-request 'httppost fields)))
    (test-equal "it sends exactly what mimepost sends"
      (form-request 'mimepost fields)
      (form-request 'httppost fields)))
  (let ((h (make-handle)))
    (curl-easy-setopt h 'httppost '(("a" "1")))
    (curl-easy-setopt h 'httppost '())
    (curl-easy-setopt h 'httpget #t)
    (test-equal "an empty form clears the form" "GET\n" (curl-easy-perform h)))
  (test-equal "invalid fields are rejected as for mimepost"
    (setopt-error-key (make-handle) 'mimepost '(("f" "x" 42 "f.txt")))
    (setopt-error-key (make-handle) 'httppost '(("f" "x" 42 "f.txt")))))

;;; The fourth element of a field is a filename, which sends the field as
;;; a file.

(test-group "mimepost filename"
  (let ((h (make-handle)))
    (curl-easy-setopt h 'mimepost
                      (list (list "up" (u8-list->bytevector '(1 0 2))
                                  "application/octet-stream" "data.bin")))
    ;; Collect, so that any buffer curl wrongly borrowed could be reused.
    (gc)
    (let ((reply (curl-easy-perform h)))
      (test-assert "the filename is sent"
        (contains? reply "name=\"up\"; filename=\"data.bin\""))
      (test-assert "the data is sent intact"
        (contains? reply (string-append "\r\n\r\n"
                                        (string (integer->char 1) #\nul
                                                (integer->char 2))
                                        "\r\n"))))))

;;; An empty form, '(), must not be taken for an empty list of strings.

(test-group "empty mimepost"
  (let ((h (make-handle)))
    (curl-easy-setopt h 'mimepost '(("field" "value")))
    (test-assert "an empty form is accepted"
      (catch #t
        (lambda () (curl-easy-setopt h 'mimepost '()) #t)
        (lambda args #f)))
    (curl-easy-setopt h 'httpget #t)
    (test-equal "and clears the form"
      "GET\n"
      (curl-easy-perform h))))

;;; copypostfields with a bytevector fell through to "unimplemented
;;; option type", and strings were cut off at the first NUL.

(test-group "copypostfields"
  (let ((h (make-handle)))
    (curl-easy-setopt h 'copypostfields (u8-list->bytevector '(65 0 66)))
    (test-equal "a bytevector is sent intact"
      (string-append "POST\n" (string #\A #\nul #\B))
      (curl-easy-perform h))
    (curl-easy-setopt h 'copypostfields (string #\x #\nul #\y))
    (test-equal "a string with a NUL is sent intact"
      (string-append "POST\n" (string #\x #\nul #\y))
      (curl-easy-perform h))))

;;; postfieldsize and postfieldsize-large went to curl unchecked, so a
;;; size larger than the postfields data made curl send the heap memory
;;; after it, and -1 made curl read the data, which has no terminating
;;; NUL, with strlen.

(define (setopt-error-message h option value)
  (catch 'misc-error
    (lambda () (curl-easy-setopt h option value) #f)
    (lambda (key subr fmt args . rest)
      (apply format #f fmt args))))

(test-group "postfieldsize is checked against the postfields data"
  (let ((h (make-handle)))
    (curl-easy-setopt h 'postfields "abc")
    (test-equal "a larger postfieldsize is refused"
      "size 10 is larger than the 3 bytes of postfields"
      (setopt-error-message h 'postfieldsize 10))
    (let ((code (curl-error-code)))
      (test-assert "a larger postfieldsize-large is refused"
        (string? (setopt-error-message h 'postfieldsize-large 10)))
      (test-equal "the refusal does not change curl-error-code"
        code (curl-error-code)))
    (test-equal "and the data is still sent whole"
      "POST\nabc" (curl-easy-perform h))
    (curl-easy-setopt h 'postfieldsize 2)
    (test-equal "a smaller postfieldsize sends a prefix"
      "POST\nab" (curl-easy-perform h))
    (curl-easy-setopt h 'postfieldsize-large 3)
    (test-equal "postfieldsize-large can restore the whole size"
      "POST\nabc" (curl-easy-perform h))
    (curl-easy-setopt h 'postfieldsize -1)
    (test-equal "-1 without a NUL sends all the data"
      "POST\nabc" (curl-easy-perform h))
    (curl-easy-setopt h 'postfields (u8-list->bytevector '(65 66 0 67)))
    (curl-easy-setopt h 'postfieldsize -1)
    (test-equal "-1 sends the data up to the first NUL"
      "POST\nAB" (curl-easy-perform h))
    (test-assert "a size below -1 is refused by curl"
      (string? (setopt-error-message h 'postfieldsize -2))))
  (let ((h (make-handle)))
    (curl-easy-setopt h 'postfields "")
    (test-assert "empty postfields have no bytes to spare"
      (string? (setopt-error-message h 'postfieldsize 1)))
    (test-equal "and send an empty POST"
      "POST\n" (curl-easy-perform h))
    (curl-easy-reset h)
    (test-equal "after curl-easy-reset the size is not limited" #f
      (setopt-error-message h 'postfieldsize 10)))
  ;; curl's own copy of copypostfields data has no terminating NUL
  ;; either: -1 made it send what followed (42 bytes of a 40-byte copy
  ;; with libcurl 8.5.0), and a larger size made it drop the copy and
  ;; read the body from stdin.
  (let ((h (make-handle))
        (data (make-string 40 #\a)))
    (curl-easy-setopt h 'copypostfields data)
    (curl-easy-setopt h 'postfieldsize -1)
    (test-equal "copypostfields: -1 sends exactly the data"
      (string-append "POST\n" data) (curl-easy-perform h))
    (test-assert "copypostfields: a larger size is refused"
      (string? (setopt-error-message h 'postfieldsize-large 41)))
    (curl-easy-setopt h 'postfieldsize 2)
    (test-equal "copypostfields: a smaller size sends a prefix"
      "POST\naa" (curl-easy-perform h))
    (test-equal "copypostfields: a size cannot grow again, as curl would drop its copy"
      "size 3 is larger than the 2 bytes of postfields"
      (setopt-error-message h 'postfieldsize 3))
    (curl-easy-setopt h 'copypostfields (string #\x #\nul #\y))
    (curl-easy-setopt h 'postfieldsize -1)
    (test-equal "copypostfields: -1 stops at the first NUL"
      "POST\nx" (curl-easy-perform h))))

(test-end "request-body")
