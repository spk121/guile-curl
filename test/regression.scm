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

;;; This file contains leftover regression tests.

(use-modules (srfi srfi-64)
             (curl))

(test-begin "regression")

(test-group "versions"
  (let ((version-string? (lambda (s)
                           (and (string? s)
                                (regexp-exec (make-regexp "^[0-9]+\\.[0-9]+\\.[0-9]+") s)
                                #t))))
    (test-assert "guile-curl-version is MAJOR.MINOR.MICRO"
      (version-string? (guile-curl-version)))
    (test-assert "curl-version is MAJOR.MINOR.MICRO"
      (version-string? (curl-version)))
    (test-assert "curl-version is not the whole description"
      (not (string-index (curl-version) #\space)))
    (test-assert "curl-version-full starts with libcurl/ and curl-version"
      (string-prefix? (string-append "libcurl/" (curl-version))
                      (curl-version-full)))))

(test-end "regression")

