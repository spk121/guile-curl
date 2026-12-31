/* Constants for guile-curl

   Copyright (c) 2011, 2013, 2025, 2026 Michael L. Gran

   This program is free software: you can redistribute it and/or modify
   it under the terms of the GNU General Public License as published by
   the Free Software Foundation; either version 3 of the License, or
   (at your option) any later version.

   This program is distributed in the hope that it will be useful,
   but WITHOUT ANY WARRANTY; without even the implied warranty of
   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
   GNU General Public License for more details.

   You should have received a copy of the GNU General Public License
   along with this program.  If not, see <http://www.gnu.org/licenses/>.  */
#ifndef CL_TYPE_H
#define CL_TYPE_H

#include <curl/curl.h>
#include <libguile.h>
#include <stdatomic.h>
#include "visibility.h"

typedef struct handle_post_tag
{
  CURL *handle;
  uint8_t *postfields;
  size_t postfieldsize;
  /* While curl sends data given with postfields or copypostfields:
     nonzero, the most a size option may ask for, and the data's length
     up to its first NUL, which is what a size of -1 means.  For
     postfields the limit is the length of the buffer above.  For
     copypostfields, curl keeps the copy only while the size never
     grows, so the limit follows each size set.  */
  int postdata_set;
  int postdata_copied;
  size_t postdata_limit;
  size_t postdata_strlen;
  // curl_off_t postfieldsize_large;
  /* The form given with CURLOPT_MIMEPOST, owned by this handle.  */
  curl_mime *mime;
  struct curl_slist *httpheader;
  struct curl_slist *http200aliases;
  struct curl_slist *mail_rcpt;
  struct curl_slist *quote;
  struct curl_slist *postquote;
  struct curl_slist *prequote;
  struct curl_slist *resolve;
  struct curl_slist *telnetoptions;
  struct curl_slist *proxyheader;
  struct curl_slist *rtspheader;
  struct curl_slist *connect_to;
  int transfers;
  /* The port given with CURLOPT_READDATA.  Curl only holds a raw pointer
     to it, so it is kept here, where the GC can see it.  */
  SCM readport;
  /* An exception thrown by Scheme code inside read_callback, saved as
     (KEY . ARGS) to be rethrown once curl_easy_perform has returned,
     or #f.  */
  SCM pending_exception;
  /* Nonzero while curl-easy-perform-to-fd runs the transfer outside
     Guile mode; read_callback must then re-enter Guile.  */
  int outside_guile;
  /* errno of a failed write in curl-easy-perform-to-fd, or 0.  */
  int write_errno;
  /* Progress of curl-easy-perform-to-fd, and a request to cancel it.
     Atomic, since they are read and set from other threads while the
     transfer runs.  */
  _Atomic curl_off_t dlnow;
  _Atomic curl_off_t dltotal;
  _Atomic int cancel;
} handle_post_t;

void DLL_PUBLIC cl_init_type (void);

int _scm_is_handle (SCM x);
handle_post_t *_scm_to_handle (SCM x);
SCM _scm_from_handle (handle_post_t *x);
size_t gc_free_handle (SCM handle);
void cl_stop_handle_cleanup (void);
SCM equalp_handle (SCM x1, SCM x2);

SCM DLL_PUBLIC cl_is_handle_p (SCM x);

int _scm_can_convert_to_slist (SCM x);
struct curl_slist *_scm_convert_to_slist (SCM x);
int _scm_can_convert_to_byte_data (SCM x);
uint8_t *_scm_convert_to_byte_data (SCM x, size_t *len);
int _scm_can_convert_to_mime (SCM x);
curl_mime *_scm_convert_to_mime (SCM x, CURL *handle);

#endif
