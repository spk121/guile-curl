;; Fetch a web page and display it.  Requires guile-curl with Guile 2.2
;; or 3.0.
(use-modules (curl))

(define handle (curl-easy-init))
(curl-easy-setopt handle 'url "http://www.gnu.org")
(display (curl-easy-perform handle))
