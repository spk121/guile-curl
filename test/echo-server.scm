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

;;; The echo HTTP server shared by the tests, and helpers for using it.
;;; The server runs in a thread of the test process, on a free port on
;;; the loopback interface, once a test calls start-echo-server!.  It
;;; cannot start while this module is being loaded: the server thread
;;; loads modules of its own, and would wait for that load to finish.

(define-module (echo-server)
  #:use-module (web server)
  #:use-module (web request)
  #:use-module (web response)
  #:use-module (web uri)
  #:use-module (ice-9 threads)
  #:use-module (rnrs bytevectors)
  #:use-module (rnrs io ports)
  #:use-module (curl)
  #:export (start-echo-server! big-body base-url make-handle contains?))

;;; The test server.  Every response body is the request method, a
;;; newline, then the request body, so tests can see exactly what curl
;;; sent.  Responses also carry an "X-Test: 1" header.  The path /big
;;; instead returns BIG-BODY, a 1 MB body containing every byte value,
;;; and the path /missing returns a 404 error.

(define big-body
  (let ((bv (make-bytevector (* 1024 1024))))
    (do ((i 0 (1+ i))) ((= i (bytevector-length bv)) bv)
      (bytevector-u8-set! bv i (modulo (* i 7) 256)))))

(define (echo-handler request body)
  (let ((path (uri-path (request-uri request))))
    (cond
     ((equal? path "/big")
      (values (build-response
               #:code 200
               #:headers '((content-type . (application/octet-stream))))
              big-body))
     ((equal? path "/missing")
      (values (build-response #:code 404) "not found"))
     (else
      (echo-reply request body)))))

(define (echo-reply request body)
  (call-with-values open-bytevector-output-port
    (lambda (port get-bytes)
      (put-bytevector port
                      (string->utf8
                       (string-append
                        (symbol->string (request-method request)) "\n")))
      (when (bytevector? body)
        (put-bytevector port body))
      (values (build-response
               #:code 200
               #:headers '((content-type . (application/octet-stream))
                           (x-test . "1")))
              (get-bytes)))))

(define base-url #f)

(define (start-echo-server!)
  "Start the echo server on a free loopback port in a new thread, and
set base-url to its URL."
  ;; A reply written to a connection curl has closed, as after a failed
  ;; upload, raises SIGPIPE, which by default kills the whole test.
  ;; Guile's server ignores SIGPIPE, but only once its thread runs, and
  ;; unless CURLOPT_NOSIGNAL is set libcurl saves the SIGPIPE action
  ;; around each transfer and restores it afterwards: a transfer made
  ;; just after the server starts can put the default back.  So ignore
  ;; SIGPIPE before any of that.
  (sigaction SIGPIPE SIG_IGN)
  (let ((sock (socket PF_INET SOCK_STREAM 0)))
    (setsockopt sock SOL_SOCKET SO_REUSEADDR 1)
    (bind sock AF_INET INADDR_LOOPBACK 0)
    (let ((port (sockaddr:port (getsockname sock))))
      ;; Listen before any request is made: until then, connecting is
      ;; refused.  run-server listens again, which does no harm.
      (listen sock 128)
      (begin-thread
       (run-server echo-handler 'http `(#:socket ,sock)))
      (set! base-url (format #f "http://127.0.0.1:~a/" port)))))

(define (make-handle)
  (let ((h (curl-easy-init)))
    (curl-easy-setopt h 'url base-url)
    ;; Never send these requests through a proxy from the environment.
    (curl-easy-setopt h 'noproxy "*")
    h))

(define (contains? str substr)
  (and (string? str) (string-contains str substr) #t))
