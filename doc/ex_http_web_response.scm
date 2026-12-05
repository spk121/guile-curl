;; Fetch a web page with its HTTP headers and parse the response with
;; Guile's (web response) module.  Requires guile-curl with Guile 2.2
;; or 3.0.
(use-modules (curl)
             (web response)
             (rnrs bytevectors)
             (rnrs io ports))

(setlocale LC_ALL "")

;; Create a Curl handle
(let ((handle (curl-easy-init)))

  ;; Set the URL from which to get the data
  (curl-easy-setopt handle 'url "https://www.gnu.org/")

  ;; Request that the HTTP headers be included in the response
  (curl-easy-setopt handle 'header #t)

  ;; Get the result as a bytevector, so that the body's bytes are kept
  ;; exactly as received
  (let* ((response-bytes (curl-easy-perform handle #t))

         ;; Create a binary port from the response.  (A string port would
         ;; re-encode any non-ASCII bytes of the body.)
         (response-port (open-bytevector-input-port response-bytes))

         ;; Have the (web response) module to parse the response
         (response (read-response response-port))

         ;; Have the (web response) module extract the body from the
         ;; response
         (response-body (read-response-body response)))

    ;; Display the unpacked HTTP headers
    (display "Response header ----------")
    (newline)
    (write response)
    (newline)
    (newline)

    ;; Display information about the HTTP body
    (format #t "The body contains ~a bytes~%"
            (bytevector-length response-body))
    (format #t "The body is of type ~A~%"
            (car (response-content-type response)))
    (format #t "The encoding of the body is ~A~%"
            (assoc-ref (response-content-type response) 'charset))))
