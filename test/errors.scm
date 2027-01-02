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

;;; Tests of how errors are reported: by the C code, by curl, from
;;; Scheme callbacks, and per thread.  They provoke failures with bad
;;; arguments, failing ports and connections to a closed port.

(use-modules (srfi srfi-64)
             (ice-9 threads)
             (rnrs io ports)
             (curl)
             (echo-server))

(test-begin "errors")

(start-echo-server!)

;;; A Scheme error inside the read callback unwound through libcurl,
;;; leaving the handle stuck in the middle of a transfer.

(test-group "errors in callbacks"
  (let ((h (make-handle))
        (port (make-custom-binary-input-port
               "failing-port"
               (lambda (bv start count) (error "read failed"))
               #f #f #f)))
    (curl-easy-setopt h 'upload #t)
    (curl-easy-setopt h 'infilesize 10)
    (curl-easy-setopt h 'httpheader '("Expect:"))
    (curl-easy-setopt h 'readdata port)
    (test-equal "the read error is raised by curl-easy-perform"
      'misc-error
      (catch #t
        (lambda () (curl-easy-perform h) 'no-error)
        (lambda (key . args) key)))
    (curl-easy-reset h)
    (curl-easy-setopt h 'url base-url)
    (curl-easy-setopt h 'noproxy "*")
    (test-equal "the handle can be used again afterwards"
      "GET\n"
      (curl-easy-perform h))))

;;; Errors from the C code were raised with scm_error and a key of #f,
;;; which made `throw' itself fail with a wrong-type-arg error and lost
;;; the intended message.

(test-group "errors from C have a proper key and message"
  (let ((h (make-handle)))
    (test-equal "invalid postfields raises misc-error with its message"
      '(misc-error "CURLOPT_POSTFIELDS requires 8-bit string or bytevector data")
      (catch #t
        (lambda () (curl-easy-setopt h 'postfields "λ") 'no-error)
        (lambda (key subr message . rest) (list key message))))))

;;; Every curl_easy_setopt failure was reported as "bad handle", and
;;; curl-error-code was not set.

(test-group "curl-easy-setopt reports curl's error"
  (let* ((h (make-handle))
         (message (catch 'misc-error
                    (lambda () (curl-easy-setopt h 'maxredirs -5) #f)
                    (lambda (key subr fmt args . rest)
                      (apply format #f fmt args)))))
    (test-assert "an error is raised" (string? message))
    (test-assert "the message is not \"bad handle\""
      (not (equal? message "bad handle")))
    (test-equal "curl-error-code is set"
      CURLE_BAD_FUNCTION_ARGUMENT
      (curl-error-code))))

;;; Only successful transfers were counted, and getinfo refuses to run
;;; before the first one, so nothing could be asked after a failure.

(define (closed-port-url)
  "Return a URL for a loopback port with nothing listening on it."
  (let ((sock (socket PF_INET SOCK_STREAM 0)))
    (bind sock AF_INET INADDR_LOOPBACK 0)
    (let ((port (sockaddr:port (getsockname sock))))
      (close-port sock)
      (format #f "http://127.0.0.1:~a/" port))))

(test-group "getinfo after a failed transfer"
  (let ((h (make-handle)))
    (curl-easy-setopt h 'url (closed-port-url))
    (test-equal "the transfer fails" #f (curl-easy-perform h))
    (test-assert "os-errno can be retrieved"
      (integer? (curl-easy-getinfo h 'os-errno)))))

;;; A rejected setopt changed curl-error-code but left curl-error-string
;;; holding the message of an earlier failed transfer.

(test-group "curl-error-string matches curl-error-code after setopt"
  (let ((h (make-handle)))
    (curl-easy-setopt h 'url (closed-port-url))
    (test-equal "the transfer fails" #f (curl-easy-perform h))
    (let ((message (catch 'misc-error
                     (lambda () (curl-easy-setopt h 'maxredirs -5) #f)
                     (lambda (key subr fmt args . rest)
                       (apply format #f fmt args)))))
      (test-equal "curl-error-code is the setopt error"
        CURLE_BAD_FUNCTION_ARGUMENT
        (curl-error-code))
      (test-equal "curl-error-string is libcurl's message for it"
        message
        (curl-error-string)))))

;;; The old names of error codes were exported but never defined.

(test-group "old error code names"
  (test-equal "CURLE_OPERATION_TIMEOUTED"
    CURLE_OPERATION_TIMEDOUT CURLE_OPERATION_TIMEOUTED)
  (test-equal "CURLE_SSL_CACERT"
    CURLE_PEER_FAILED_VERIFICATION CURLE_SSL_CACERT))

;;; The error code and error string were process-wide, so a failure in
;;; one thread overwrote the error another thread was about to read.

(test-group "error state is per thread"
  (let ((h (make-handle)))
    (curl-easy-setopt h 'url (closed-port-url))
    (curl-easy-perform h)
    (let ((main-code (curl-error-code))
          (main-string (curl-error-string)))
      (join-thread
       (begin-thread
        (let ((h2 (make-handle)))
          (curl-easy-setopt h2 'url "nosuchprotocol://example/")
          (curl-easy-perform h2))))
      (test-equal "the main thread's error code is CURLE_COULDNT_CONNECT"
        CURLE_COULDNT_CONNECT main-code)
      (test-equal "another thread's failure does not change it"
        main-code (curl-error-code))
      (test-equal "nor the error string"
        main-string (curl-error-string)))))

;;; A wrong argument for 'readdata reported "unimplemented type:
;;; input-port" because input-port was missing from the list of
;;; implemented types.

(test-group "readdata wrong type"
  (let ((h (make-handle)))
    (test-equal "a non-port argument is reported as a wrong type"
      "wrong type arg: not a port"
      (catch 'misc-error
        (lambda () (curl-easy-setopt h 'readdata "not a port") #f)
        (lambda (key subr fmt args . rest) (apply format #f fmt args))))))

(test-end "errors")
