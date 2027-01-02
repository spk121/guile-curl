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

;;; Tests of options, getinfo values and procedures that depend on the
;;; version of libcurl, and of connection-level procedures: connect-to,
;;; connect-only with curl-easy-send and curl-easy-receive, and
;;; curl-easy-upkeep.  Each checks what libcurl provides, or that a
;;; missing feature is reported clearly.

(use-modules (srfi srfi-64)
             (rnrs bytevectors)
             (curl)
             (echo-server))

(test-begin "options")

(start-echo-server!)

;;; CURLINFO_SPEED_UPLOAD_T was exported but missing from the C code,
;;; so asking for it raised an "unimplemented option type" error.

(test-group "getinfo speed-upload-t"
  (let ((h (make-handle)))
    (curl-easy-perform h)
    (test-assert "returns an integer"
      (integer? (curl-easy-getinfo h 'speed-upload-t)))))

;;; 'connect-to was accepted by the Scheme layer but not handled in C,
;;; so it always raised an error.

(test-group "connect-to"
  (let* ((h (make-handle))
         (port (string->number
                (car (last-pair (string-split
                                 (string-trim-right base-url #\/) #\:))))))
    ;; Host names under .invalid never resolve, so the request can only
    ;; succeed if curl connects where 'connect-to tells it to.
    (curl-easy-setopt h 'url "http://guile-curl-test.invalid/")
    (curl-easy-setopt h 'connect-to
                      (list (format #f "guile-curl-test.invalid:80:127.0.0.1:~a"
                                    port)))
    (test-equal "the request reaches the host given by connect-to"
      "GET\n"
      (curl-easy-perform h))
    (test-assert "connect-to can be set again"
      (catch #t
        (lambda () (curl-easy-setopt h 'connect-to '()) #t)
        (lambda args #f)))))

;;; Options and getinfo values were guarded with #ifdef, but libcurl
;;; declares them as enum constants, not macros, so the guards were
;;; never true and these were always #f.  Options from libcurl 7.76.0 or
;;; earlier (the minimum supported) must always exist; newer getinfo
;;; values exist when libcurl is new enough.

(test-group "version-dependent constants"
  (test-assert "CURLOPT_DOH_URL (7.62.0) is defined"
    (integer? (@@ (curl) CURLOPT_DOH_URL)))
  (test-assert "CURLE_RECURSIVE_API_CALL (7.59.0) is defined"
    (integer? CURLE_RECURSIVE_API_CALL))
  (let ((h (make-handle)))
    (test-assert "'doh-url can be set"
      (catch #t
        (lambda () (curl-easy-setopt h 'doh-url "") #t)
        (lambda args #f)))
    (curl-easy-perform h)
    (test-assert "getinfo conn-id works when libcurl has it (8.2.0)"
      (or (not CURLINFO_CONN_ID)
          (integer? (curl-easy-getinfo h 'conn-id))))
    ;; xfer-id is a curl_off_t, but was read into a long, which is 32
    ;; bits on Windows: curl wrote 8 bytes into 4.  64-bit Linux cannot
    ;; show the overflow, only that the value is right.
    (let ((first (and CURLINFO_XFER_ID (curl-easy-getinfo h 'xfer-id))))
      (curl-easy-perform h)
      (test-assert "getinfo xfer-id works when libcurl has it (8.2.0)"
        (or (not CURLINFO_XFER_ID)
            (and (integer? first) (>= first 0))))
      (test-assert "and grows with each transfer"
        (or (not CURLINFO_XFER_ID)
            (> (curl-easy-getinfo h 'xfer-id) first))))))

;;; Options, getinfo values and procedures added for libcurl 8.15
;;; (spk121/guile-curl#16).

(define (setopt-ok? h option value)
  (catch #t
    (lambda () (curl-easy-setopt h option value) #t)
    (lambda args #f)))

(test-group "new options"
  (let ((h (make-handle)))
    (test-assert "boolean: ssl-verifystatus" (setopt-ok? h 'ssl-verifystatus #f))
    (test-assert "integer: ssl-options"
      (setopt-ok? h 'ssl-options CURLSSLOPT_NO_REVOKE))
    (test-assert "string: pinnedpublickey" (setopt-ok? h 'pinnedpublickey ""))
    (test-assert "list of strings: proxyheader"
      (setopt-ok? h 'proxyheader '("X-Proxy: 1")))
    (test-assert "list of strings: rtspheader"
      (setopt-ok? h 'rtspheader '("X-Rtsp: 1")))
    (test-assert "blob: sslcert-blob, as a bytevector"
      (setopt-ok? h 'sslcert-blob (u8-list->bytevector '(1 2 3))))
    (test-assert "blob: sslkey-blob, as a string"
      (setopt-ok? h 'sslkey-blob "not a key"))
    (test-equal "a blob rejects other types"
      #f (setopt-ok? h 'sslcert-blob 42))
    ;; An empty blob clears the option.  (Newer versions of libcurl reject
    ;; a blob of length 0, so guile-curl passes NULL instead.)
    (test-assert "an empty blob clears sslcert-blob"
      (setopt-ok? h 'sslcert-blob #vu8()))
    (test-assert "an empty string clears sslkey-blob"
      (setopt-ok? h 'sslkey-blob ""))
    (test-equal "the handle still works" "GET\n" (curl-easy-perform h)))

  (let ((h (make-handle)))
    (curl-easy-setopt h 'url (string-append base-url "missing"))
    (test-assert "without failonerror a 404 is returned as a body"
      (string? (curl-easy-perform h)))
    (curl-easy-setopt h 'failonerror #t)
    (test-equal "with failonerror a 404 fails" #f (curl-easy-perform h))
    (test-equal "with CURLE_HTTP_RETURNED_ERROR"
      CURLE_HTTP_RETURNED_ERROR (curl-error-code)))

  (let ((h (make-handle)))
    (if (@@ (curl) CURLOPT_PROTOCOLS_STR)
        (begin
          (curl-easy-setopt h 'protocols-str "ftp")
          (test-equal "protocols-str restricts the protocols"
            #f (curl-easy-perform h)))
        (test-assert "protocols-str is reported as unsupported"
          (not (setopt-ok? h 'protocols-str "ftp")))))

  ;; tcp-keepcnt needs libcurl 8.9.0; check the error on older ones.
  (let ((h (make-handle)))
    (if (@@ (curl) CURLOPT_TCP_KEEPCNT)
        (test-assert "tcp-keepcnt can be set" (setopt-ok? h 'tcp-keepcnt 3))
        (test-equal "an option libcurl lacks raises a clear error"
          "option tcp-keepcnt is not supported by this version of libcurl"
          (catch #t
            (lambda () (curl-easy-setopt h 'tcp-keepcnt 3) #f)
            (lambda (key subr fmt args . rest)
              (apply format #f fmt args)))))))

(test-group "new getinfo values"
  (let ((h (make-handle)))
    (curl-easy-setopt h 'url (string-append base-url "big"))
    (curl-easy-perform h #t)
    (test-equal "content-type" "application/octet-stream"
      (curl-easy-getinfo h 'content-type))
    (test-equal "certinfo is empty without TLS" '()
      (curl-easy-getinfo h 'certinfo))))

(test-group "response headers"
  (let ((h (make-handle)))
    (curl-easy-perform h)
    ;; The header API needs libcurl 7.83.0; older ones raise an error.
    (if (catch 'misc-error
          (lambda () (curl-easy-header h "X-Test") #t)
          (lambda args #f))
        (begin
          (test-equal "curl-easy-header" "1" (curl-easy-header h "X-Test"))
          (test-equal "is case-insensitive" "1" (curl-easy-header h "x-test"))
          (test-equal "returns #f for a missing header" #f
            (curl-easy-header h "X-No-Such-Header"))
          (test-equal "returns #f for a missing occurrence" #f
            (curl-easy-header h "X-Test" 1))
          (test-equal "curl-easy-headers lists the headers" "1"
            (assoc-ref (map (lambda (p) (cons (string-downcase (car p)) (cdr p)))
                            (curl-easy-headers h))
                       "x-test")))
        (test-equal "raises an error on older libcurl" 'misc-error
          (catch #t (lambda () (curl-easy-header h "X-Test") #f)
            (lambda (key . args) key))))))

(define (receive-until h done? timeout-seconds)
  "Receive from H until DONE? accepts the text so far, the connection
closes, or TIMEOUT-SECONDS pass.  Returns the text received."
  (let ((deadline (+ (current-time) timeout-seconds)))
    (let loop ((text ""))
      (if (or (done? text) (> (current-time) deadline))
          text
          (let ((bv (curl-easy-receive h 4096)))
            (cond
             ((not bv)                  ; CURLE_AGAIN: nothing yet
              (usleep 10000)
              (loop text))
             ((zero? (bytevector-length bv)) text)   ; connection closed
             (else
              (loop (string-append text (utf8->string bv))))))))))

(test-group "send and receive"
  (let ((h (make-handle)))
    (curl-easy-setopt h 'connect-only #t)
    (curl-easy-perform h)
    (let ((request "GET / HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n"))
      (test-equal "curl-easy-send sends the request"
        (string-length request)
        (curl-easy-send h request))
      (let ((reply (receive-until h (lambda (text) (string-suffix? "GET\n" text))
                                  10)))
        (test-assert "curl-easy-receive gets the response"
          (and (string-prefix? "HTTP/1." reply)
               (string-suffix? "\r\n\r\nGET\n" reply))))))
  (let ((h (make-handle)))
    (test-equal "send without a connection fails" #f
      (curl-easy-send h #vu8(1 2 3)))))

(test-group "upkeep"
  (let ((h (make-handle)))
    (curl-easy-perform h)
    (test-equal "curl-easy-upkeep" #t (curl-easy-upkeep h))))

(test-end "options")
