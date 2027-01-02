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

;;; Tests against a minimal FTP server, run in threads of this process
;;; on a free port on the loopback interface, serving one file.

(use-modules (srfi srfi-64)
             (ice-9 threads)
             (ice-9 rdelim)
             (rnrs bytevectors)
             (rnrs io ports)
             (curl)
             (echo-server))

(test-begin "ftp")

;;; curl-easy-perform left HEADERDATA and WRITEDATA pointing at its own
;;; (then dead) stack frame when it returned, and only the next call
;;; cleared them.  curl can deliver data after the transfer, for example
;;; the reply to the QUIT that closes an FTP connection, sent when the
;;; handle is cleaned up or collected.  A minimal FTP server, serving
;;; one file, gives libcurl a reply to deliver then.  Recent libcurl
;;; versions do not use the handle's callbacks for it, so these tests
;;; can only catch a crash with older ones.

(define ftp-quit-count 0)
(define ftp-mutex (make-mutex))

(define (ftp-session client)
  (define (send line)
    (put-string client (string-append line "\r\n"))
    (force-output client))
  (send "220 test ftp server")
  (let loop ((data #f))
    (let ((line (read-line client)))
      (unless (eof-object? line)
        (let* ((line (string-trim-right line #\return))
               (verb (string-upcase
                      (car (string-split line #\space)))))
          (cond
           ((string=? verb "QUIT")
            (with-mutex ftp-mutex
              (set! ftp-quit-count (1+ ftp-quit-count)))
            (send "221 goodbye, sent while the connection closes"))
           ((string=? verb "EPSV")
            (let ((sock (socket PF_INET SOCK_STREAM 0)))
              (bind sock AF_INET INADDR_LOOPBACK 0)
              (listen sock 1)
              (send (format #f "229 Entering Extended Passive Mode (|||~a|)"
                            (sockaddr:port (getsockname sock))))
              (loop sock)))
           ((string=? verb "RETR")
            (send "150 sending")
            (let ((conn (car (accept data))))
              (put-string conn "hello\n")
              (close-port conn)
              (close-port data))
            (send "226 done")
            (loop #f))
           (else
            (send (cond
                   ((string=? verb "USER") "331 password please")
                   ((string=? verb "PASS") "230 logged in")
                   ((string=? verb "PWD") "257 \"/\"")
                   ((string=? verb "TYPE") "200 ok")
                   ((string=? verb "SIZE") "213 6")
                   (else "502 not implemented")))
            (loop data)))))))
  (close-port client))

(define ftp-url
  (let ((sock (socket PF_INET SOCK_STREAM 0)))
    ;; Writing to a connection curl has closed must not kill the test
    ;; with SIGPIPE.  (See start-echo-server! in echo-server.scm.)
    (sigaction SIGPIPE SIG_IGN)
    (setsockopt sock SOL_SOCKET SO_REUSEADDR 1)
    (bind sock AF_INET INADDR_LOOPBACK 0)
    (listen sock 16)
    (begin-thread
     (let loop ()
       (let ((client (car (accept sock))))
         (begin-thread (ftp-session client))
         (loop))))
    (format #f "ftp://127.0.0.1:~a/file.txt"
            (sockaddr:port (getsockname sock)))))

(define (ftp-quits)
  (with-mutex ftp-mutex ftp-quit-count))

(define (wait-for-quits n seconds)
  "Wait up to SECONDS for the server to have seen N QUITs."
  (let loop ((tries (* 100 seconds)))
    (cond ((>= (ftp-quits) n) #t)
          ((zero? tries) #f)
          (else (usleep 10000) (loop (- tries 1))))))

(test-group "data during connection shutdown"
  (let* ((h (curl-easy-init))
         (result (begin
                   (curl-easy-setopt h 'url ftp-url)
                   (curl-easy-setopt h 'noproxy "*")
                   (curl-easy-perform h #f #t))))
    ;; A libcurl built without FTP refuses the URL; then there is
    ;; nothing to test.  Any other failure still fails the tests.
    (when (and (not result)
               (= (curl-error-code) CURLE_UNSUPPORTED_PROTOCOL))
      (test-skip 4))
    (test-assert "FTP replies are returned as headers"
      (and (list? result) (contains? (car result) "226 done")))
    (test-equal "with the file as the body" "hello\n"
      (and (list? result) (cadr result)))
    ;; Whether libcurl sends QUIT here, and from which handle, depends
    ;; on its version: 8.5.0 sends it from an internal handle, and
    ;; newer ones, as on Debian GNU/Hurd, may not send it at all.  When
    ;; no QUIT arrives, nothing was delivered during shutdown, so the
    ;; test is skipped rather than passed.  It can only show harm by
    ;; crashing.
    (let ((before (ftp-quits)))
      (curl-easy-cleanup h)
      (unless (wait-for-quits (+ before 1) 2)
        (test-skip 1))
      (test-assert "curl-easy-cleanup after an FTP transfer is harmless" #t))
    (let ((h (curl-easy-init))
          (before (ftp-quits)))
      (curl-easy-setopt h 'url ftp-url)
      (curl-easy-setopt h 'noproxy "*")
      (curl-easy-perform h #f #t)
      (set! h #f)
      ;; Finalizers may not run at once; more allocation helps.
      (let loop ((i 0))
        (unless (or (> (ftp-quits) before) (= i 50))
          (make-bytevector 1000000) (gc) (usleep 20000)
          (loop (1+ i))))
      (unless (> (ftp-quits) before)
        (test-skip 1))
      (test-assert "collecting the handle after an FTP transfer is harmless"
        #t))))

(test-end "ftp")
