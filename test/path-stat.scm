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

;;; Telling a symbolic link from the file it points to, from a response
;;; header, without following the link.
;;;
;;; A container engine (Docker or Podman) describes a path in a
;;; container in the X-Docker-Container-Path-Stat header of its reply to
;;; HEAD /containers/{id}/archive?path=PATH: base64 JSON with the
;;; path's name, size, mode, mtime and linkTarget.  The mode is a Go
;;; os.FileMode, whose bit 27 (os.ModeSymlink) is set for a link.  A GET
;;; of the same path cannot tell: Podman's archive of a link holds the
;;; file the link points to, under the link's name.  So a client asks
;;; with HEAD, reads the header with curl-easy-header, and only fetches
;;; the archive of a path that is not a link.
;;;
;;; These tests run a small imitation of the engine's API in a thread of
;;; this process, on a Unix socket as the real engines use, and check
;;; each step of that with curl.

(use-modules (srfi srfi-1)
             (srfi srfi-64)
             (web server)
             (web request)
             (web response)
             (web uri)
             (ice-9 regex)
             (ice-9 threads)
             (rnrs bytevectors)
             (curl))

(test-begin "path-stat")

;;; Base64, which Guile does not provide.  The engines encode the header
;;; with Go's base64.URLEncoding, whose alphabet ends in - and _ rather
;;; than + and /; the decoder accepts both alphabets.

(define url-alphabet
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")

(define (base64-url-encode bv)
  (let ((n (bytevector-length bv)))
    (let loop ((i 0) (out '()))
      (if (>= i n)
          (list->string (reverse out))
          (let* ((b0 (bytevector-u8-ref bv i))
                 (b1 (if (< (+ i 1) n) (bytevector-u8-ref bv (+ i 1)) 0))
                 (b2 (if (< (+ i 2) n) (bytevector-u8-ref bv (+ i 2)) 0))
                 (w (logior (ash b0 16) (ash b1 8) b2))
                 (c (lambda (shift)
                      (string-ref url-alphabet
                                  (logand (ash w (- shift)) 63)))))
            (loop (+ i 3)
                  (append (list (if (< (+ i 2) n) (c 0) #\=)
                                (if (< (+ i 1) n) (c 6) #\=)
                                (c 12)
                                (c 18))
                          out)))))))

(define (base64-char-value ch)
  (cond
   ((char=? ch #\+) 62)
   ((char=? ch #\/) 63)
   (else (string-index url-alphabet ch))))

(define (base64-decode str)
  (let loop ((chars (string->list (string-trim-right str #\=)))
             (bits 0) (nbits 0) (out '()))
    (if (null? chars)
        (u8-list->bytevector (reverse out))
        (let ((bits (logior (ash bits 6) (base64-char-value (car chars))))
              (nbits (+ nbits 6)))
          (if (>= nbits 8)
              (loop (cdr chars)
                    (logand bits (1- (ash 1 (- nbits 8))))
                    (- nbits 8)
                    (cons (ash bits (- 8 nbits)) out))
              (loop (cdr chars) bits nbits out))))))

;;; The imitation engine.  Container "box" holds /etc/target, a regular
;;; file, and /etc/link, a symbolic link to it.  HEAD of the archive of
;;; /quiet succeeds without the header, as an engine that does not send
;;; it would.  As Podman does, GET of the archive of /etc/link returns
;;; the target's contents.  Every request is logged, so the tests can
;;; see what curl asked for.

(define os-mode-symlink (ash 1 27))

(define files
  ;; path -> name, size, mode, link target
  `(("/etc/target" "target" 6 #o644 "")
    ("/etc/link" "link" 11 ,(logior os-mode-symlink #o777) "/etc/target")))

(define file-contents "hello\n")

(define (stat-json path)
  (let ((f (assoc-ref files path)))
    (format #f "{\"name\":~s,\"size\":~a,\"mode\":~a,\"mtime\":~s,\"linkTarget\":~s}"
            (first f) (second f) (third f)
            "2026-12-13T08:00:00Z" (fourth f))))

(define request-log '())
(define log-mutex (make-mutex))

(define (log-request! method path)
  (with-mutex log-mutex
    (set! request-log (cons (list method path) request-log))))

(define (take-request-log!)
  (with-mutex log-mutex
    (let ((log (reverse request-log)))
      (set! request-log '())
      log)))

(define (query-path request)
  (let ((query (uri-query (request-uri request))))
    (and query
         (string-prefix? "path=" query)
         (uri-decode (substring query 5)))))

(define (engine-handler request body)
  (let* ((method (request-method request))
         (parts (split-and-decode-uri-path (uri-path (request-uri request))))
         (path (query-path request)))
    (log-request! method path)
    (cond
     ((not (equal? parts '("containers" "box" "archive")))
      (values (build-response #:code 404) "no such container"))
     ((equal? path "/quiet")
      (values (build-response #:code 200) ""))
     ((not (assoc path files))
      (values (build-response #:code 404) "no such file"))
     ((eq? method 'HEAD)
      (values (build-response
               #:code 200
               #:headers `((x-docker-container-path-stat
                            . ,(base64-url-encode
                                (string->utf8 (stat-json path))))))
              ""))
     (else
      ;; Stands in for a tar archive; for the link, Podman sends the
      ;; target's contents.
      (values (build-response
               #:code 200
               #:headers '((content-type . (application/x-tar))))
              (string-append "archive of " path ": " file-contents))))))

(define socket-file
  (let* ((port (mkstemp! (string-copy
                          (string-append (or (getenv "TMPDIR") "/tmp")
                                         "/guile-curl-engine-XXXXXX"))))
         (name (port-filename port)))
    (close-port port)
    (delete-file name)
    name))

(let ((sock (socket PF_UNIX SOCK_STREAM 0)))
  (bind sock AF_UNIX socket-file)
  ;; Listen before any request is made: until then, connecting to the
  ;; socket fails with ECONNREFUSED.  run-server listens again, which
  ;; does no harm.
  (listen sock 128)
  (begin-thread
   (run-server engine-handler 'http `(#:socket ,sock))))

;;; The client side, as a program using guile-curl would write it.

(define (archive-url container path)
  (string-append "http://engine/containers/" container
                 "/archive?path=" (uri-encode path)))

(define (engine-handle container path)
  (let ((h (curl-easy-init)))
    (curl-easy-setopt h 'unix-socket-path socket-file)
    (curl-easy-setopt h 'noproxy "*")
    (curl-easy-setopt h 'url (archive-url container path))
    h))

(define (head-path-stat h)
  "Ask with HEAD on handle H.  Return the response code and the
X-Docker-Container-Path-Stat header, or #f if there is none."
  (curl-easy-setopt h 'nobody #t)
  (curl-easy-perform h)
  (values (curl-easy-getinfo h 'response-code)
          (curl-easy-header h "X-Docker-Container-Path-Stat")))

(define (json-number json key)
  (let ((m (string-match (string-append "\"" key "\":([0-9]+)") json)))
    (and m (string->number (match:substring m 1)))))

(define (json-string json key)
  (let ((m (string-match (string-append "\"" key "\":\"([^\"]*)\"") json)))
    (and m (match:substring m 1))))

(define (symlink-mode? mode)
  (logtest mode os-mode-symlink))

;;; The header API needs libcurl 7.83.0; older ones raise an error.

(define header-api?
  (let ((h (engine-handle "box" "/etc/target")))
    (curl-easy-perform h)
    (catch 'misc-error
      (lambda () (curl-easy-header h "Content-Type") #t)
      (lambda args #f))))

(take-request-log!)

(if (not header-api?)
    (test-skip 1000))

(test-group "HEAD reports a symbolic link without following it"
  (let ((h (engine-handle "box" "/etc/link")))
    (call-with-values (lambda () (head-path-stat h))
      (lambda (code header)
        (test-equal "the request succeeds" 200 code)
        (test-assert "the header is there" (string? header))
        (test-equal "curl-easy-header is case-insensitive" header
          (curl-easy-header h "x-docker-container-path-stat"))
        (let ((json (utf8->string (base64-decode header))))
          (test-equal "the header decodes to the path's description"
            (stat-json "/etc/link") json)
          (test-equal "name" "link" (json-string json "name"))
          (test-assert "the mode has os.ModeSymlink set"
            (symlink-mode? (json-number json "mode")))
          (test-equal "the permission bits are in the low bits of the mode"
            #o777 (logand (json-number json "mode") #o777))
          (test-equal "linkTarget is the link's target"
            "/etc/target" (json-string json "linkTarget")))
        (test-equal "no archive was downloaded" 0
          (curl-easy-getinfo h 'size-download-t))
        (test-equal "the engine saw one HEAD and nothing else"
          '((HEAD "/etc/link"))
          (take-request-log!))))))

(test-group "HEAD reports a regular file"
  (let ((h (engine-handle "box" "/etc/target")))
    (call-with-values (lambda () (head-path-stat h))
      (lambda (code header)
        (test-equal "the request succeeds" 200 code)
        (let ((json (utf8->string (base64-decode header))))
          (test-assert "the mode does not have os.ModeSymlink set"
            (not (symlink-mode? (json-number json "mode"))))
          (test-equal "size" 6 (json-number json "size"))
          (test-equal "linkTarget is empty" "" (json-string json "linkTarget")))))
    (take-request-log!)))

(test-group "a link is not followed; its target is fetched by its own name"
  ;; What a client does: fetch the archive of a path only after HEAD
  ;; says it is not a link, and otherwise look at the target instead.
  (define (fetch-unless-link path)
    (let ((h (engine-handle "box" path)))
      (call-with-values (lambda () (head-path-stat h))
        (lambda (code header)
          (let* ((json (utf8->string (base64-decode header)))
                 (target (json-string json "linkTarget")))
            (if (symlink-mode? (json-number json "mode"))
                (list 'link target)
                (begin
                  ;; The same handle, back to an ordinary GET.
                  (curl-easy-setopt h 'nobody #f)
                  (curl-easy-setopt h 'httpget #t)
                  (list 'file (curl-easy-perform h)))))))))
  (test-equal "the link is reported, not fetched"
    '(link "/etc/target")
    (fetch-unless-link "/etc/link"))
  (test-equal "and only HEAD reached the engine"
    '((HEAD "/etc/link"))
    (take-request-log!))
  (test-equal "the target is fetched as a file"
    '(file "archive of /etc/target: hello\n")
    (fetch-unless-link "/etc/target"))
  (test-equal "with HEAD, then GET"
    '((HEAD "/etc/target") (GET "/etc/target"))
    (take-request-log!))
  (test-equal "a GET of the link would have returned the target's contents"
    "archive of /etc/link: hello\n"
    (curl-easy-perform (engine-handle "box" "/etc/link")))
  (take-request-log!))

(test-group "nothing at the path, or no such container"
  (call-with-values (lambda () (head-path-stat (engine-handle "box" "/nothing")))
    (lambda (code header)
      (test-equal "a missing path is 404" 404 code)
      (test-equal "without the header" #f header)))
  (call-with-values (lambda () (head-path-stat (engine-handle "nobox" "/etc/link")))
    (lambda (code header)
      (test-equal "a missing container is 404" 404 code)
      (test-equal "without the header" #f header)))
  (take-request-log!))

(test-group "an engine that does not send the header"
  (call-with-values (lambda () (head-path-stat (engine-handle "box" "/quiet")))
    (lambda (code header)
      (test-equal "the request succeeds" 200 code)
      (test-equal "curl-easy-header returns #f" #f header)))
  (take-request-log!))

(test-group "headers belong to the latest transfer"
  (let ((h (engine-handle "box" "/etc/link")))
    (head-path-stat h)
    (curl-easy-setopt h 'url (archive-url "box" "/quiet"))
    (call-with-values (lambda () (head-path-stat h))
      (lambda (code header)
        (test-equal "a reused handle does not keep the earlier header"
          #f header))))
  (take-request-log!))

(test-group "base64 decoding"
  ;; Strings whose encodings use the characters that differ between the
  ;; URL-safe and standard alphabets.
  (test-equal "URL-safe alphabet" #vu8(251 255 191)
    (base64-decode (base64-url-encode #vu8(251 255 191))))
  (test-equal "standard alphabet" #vu8(251 255 191)
    (base64-decode "+/+/")))

(false-if-exception (delete-file socket-file))

(test-end "path-stat")
