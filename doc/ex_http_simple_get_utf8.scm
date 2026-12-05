;; Fetch a web page as UTF-8 text and display it.  Requires guile-curl
;; with Guile 2.2 or 3.0.
(use-modules (curl)
             (rnrs bytevectors))

(setlocale LC_ALL "")
(define handle (curl-easy-init))
(curl-easy-setopt handle 'url "http://www.gnu.org")
(display (utf8->string (curl-easy-perform handle #t)))
