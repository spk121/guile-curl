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

;;; Tests for memory-management bugs in the C code: pointers into dead
;;; stack frames, objects the GC could collect while curl used them, and
;;; buffers.  They provoke the bugs with deep C stacks, explicit garbage
;;; collection and weak references, and talk to the echo server.

(use-modules (srfi srfi-64)
             (ice-9 weak-vector)
             (rnrs bytevectors)
             (curl)
             (echo-server))

(test-begin "memory")

(start-echo-server!)

;;; A request made with header? true left curl's HEADERDATA pointing at
;;; a dead stack frame, which the next request without headers used.
;;; Made from the same C stack depth, the second request would reuse the
;;; same frame and hide the bug, so it is made from a deeper C stack:
;;; each with-continuation-barrier re-enters the VM from C.

(define (call-with-deeper-c-stack depth thunk)
  (if (zero? depth)
      (thunk)
      (with-continuation-barrier
       (lambda () (call-with-deeper-c-stack (- depth 1) thunk)))))

(test-group "header callback is cleared between transfers"
  (let* ((h (make-handle))
         (first (curl-easy-perform h #f #t))
         (second (call-with-deeper-c-stack
                  20 (lambda () (curl-easy-perform h)))))
    (test-assert "headers are returned when requested"
      (and (list? first) (contains? (car first) "X-Test: 1")))
    (test-equal "body of the request with headers" "GET\n" (cadr first))
    (test-equal "next request without headers returns only the body"
      "GET\n" second)))

;;; The CURLOPT_READDATA port was only referenced from curl, so the GC
;;; could collect it while curl still used it.

(define (set-upload-port! h weak data)
  (let ((port (open-input-string data)))
    (weak-vector-set! weak 0 port)
    (curl-easy-setopt h 'readdata port)))

(test-group "readdata port is kept alive"
  (let ((h (make-handle))
        (weak (make-weak-vector 1 #f))
        (data (make-string 500 #\x)))
    (set-upload-port! h weak data)
    (gc) (gc) (gc)
    (test-assert "port is not collected while the handle holds it"
      (weak-vector-ref weak 0))
    (curl-easy-setopt h 'upload #t)
    (curl-easy-setopt h 'infilesize (string-length data))
    (curl-easy-setopt h 'httpheader '("Expect:"))
    (test-equal "uploaded data comes from the port"
      (string-append "PUT\n" data)
      (curl-easy-perform h))))

;;; Received data was appended by copying the whole body again for each
;;; chunk.  Check that the buffered replacement returns large bodies
;;; intact, with one character per byte in string mode.

(test-group "large response bodies"
  (let ((h (make-handle)))
    (curl-easy-setopt h 'url (string-append base-url "big"))
    (test-assert "as a bytevector"
      (bytevector=? big-body (curl-easy-perform h #t)))
    (test-assert "as a string, one character per byte"
      (let ((str (curl-easy-perform h #f)))
        (and (= (string-length str) (bytevector-length big-body))
             (let loop ((i 0))
               (or (= i (string-length str))
                   (and (= (char->integer (string-ref str i))
                           (bytevector-u8-ref big-body i))
                        (loop (1+ i))))))))))

(test-end "memory")
