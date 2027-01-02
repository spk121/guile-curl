/* Functions for guile-curl

   Copyright (c) 2011, 2013, 2014, 2016, 2025, 2026 Michael L. Gran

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
#include <config.h>
#include <libguile.h>
#include <curl/curl.h>
#include <string.h>
#include <ctype.h>
#include <stdint.h>
#include <errno.h>
#include <unistd.h>
#include "type.h"
#include "func.h"

static size_t write_callback (void *ptr, size_t size, size_t nmemb,
                              void *port);
static size_t read_callback (void *ptr, size_t size, size_t nmemb,
                             void *port);

/* The error state reported by curl-error-code and curl-error-string.
   It is per thread, so that one thread's failure does not overwrite
   the error another thread is about to read.  (GUILE_CURL_THREAD_LOCAL
   comes from configure, since Guile's SCM_THREAD_LOCAL may be empty.)  */
static GUILE_CURL_THREAD_LOCAL CURLcode error_code = CURLE_OK;
static GUILE_CURL_THREAD_LOCAL char error_string[CURL_ERROR_SIZE+1] = "";

/* Record a libcurl failure outside a transfer, so that curl-error-code
   and curl-error-string agree: the code, and libcurl's message for it.  */
static void
record_error (CURLcode code)
{
  error_code = code;
  snprintf (error_string, sizeof error_string, "%s",
            curl_easy_strerror (code));
}

/* Record a failed transfer.  During a transfer, CURLOPT_ERRORBUFFER
   points at error_string, so libcurl has usually written a detailed
   message there (it clears the buffer when the transfer starts); fall
   back to its message for the code if it has not.  */
static void
record_transfer_error (CURLcode code)
{
  error_code = code;
  if (error_string[0] == '\0')
    snprintf (error_string, sizeof error_string, "%s",
              curl_easy_strerror (code));
}

/* The write callback a handle has between transfers: it drops whatever
   curl delivers, such as a server's reply while a connection is being
   closed, and refers to no memory.  */
static size_t
discard_callback (void *ptr, size_t size, size_t nmemb, void *userdata)
{
  (void) ptr;
  (void) userdata;
  return size * nmemb;
}

/* Undo the callbacks that a transfer pointed at buffers in its caller's
   stack frame.  curl can still deliver data to a handle after the
   transfer has returned, for example a reply to the QUIT that closes an
   FTP, POP3 or IMAP connection, which may happen in curl-easy-cleanup or
   when the handle is garbage collected, so no pointer to that frame may
   stay in the handle.  */
static void
clear_transfer_callbacks (CURL *handle)
{
  curl_easy_setopt (handle, CURLOPT_HEADERFUNCTION, NULL);
  curl_easy_setopt (handle, CURLOPT_HEADERDATA, NULL);
  curl_easy_setopt (handle, CURLOPT_WRITEFUNCTION, discard_callback);
  curl_easy_setopt (handle, CURLOPT_WRITEDATA, NULL);
}

/* Received data (body or headers) is collected here by write_callback
   and converted to a Scheme object once, after the transfer.  */
struct recv_buffer
{
  char *data;
  size_t len;
  size_t cap;
};

/* Errors must not unwind through libcurl's stack frames: curl forbids
   longjmp out of its callbacks, and doing so leaves the easy handle in
   the middle of a transfer.  So read_callback runs its Scheme code under
   a catch, stores any exception, and tells curl to abort.  */
static SCM
store_exception_handler (void *data, SCM key, SCM args)
{
  *(SCM *) data = scm_cons (key, args);
  return SCM_BOOL_F;
}

/* Options every new or reset handle starts with.

   With a synchronous DNS resolver, libcurl implements DNS timeouts with
   SIGALRM and siglongjmp, which is unsafe in a multithreaded program,
   and a Guile process always has several threads.  libcurl's
   documentation says such programs must set CURLOPT_NOSIGNAL, so do so
   by default in that case.  With an asynchronous resolver (threaded or
   c-ares) libcurl does not use SIGALRM, and the default is left alone.
   Either way, (curl-easy-setopt h 'nosignal ...) overrides it.  */
static void
set_default_options (CURL *handle)
{
  if (!(curl_version_info (CURLVERSION_NOW)->features & CURL_VERSION_ASYNCHDNS))
    curl_easy_setopt (handle, CURLOPT_NOSIGNAL, 1L);
}

SCM DLL_PUBLIC cl_easy_init ()
{
  CURL *handle;
  handle_post_t *hp;

  handle = curl_easy_init ();

  if (handle == NULL)
    {
      scm_misc_error ("curl-easy-init",
                      "initialization failure",
                      SCM_EOL);
    }

  /* Allocated from the GC heap, not with malloc, so that the GC scans
     its SCM fields (such as readport).  The smob keeps it alive.  */
  hp = scm_gc_malloc (sizeof (handle_post_t), "curl handle");
  memset (hp, 0, sizeof (handle_post_t));
  hp->handle = handle;
  set_default_options (handle);
  hp->readport = SCM_BOOL_F;
  hp->pending_exception = SCM_BOOL_F;
  atomic_init (&hp->dlnow, 0);
  atomic_init (&hp->dltotal, 0);
  atomic_init (&hp->cancel, 0);

  if (0)
    {
      fprintf (stderr, "Allocating <#handle %p>\n", hp);
      fprintf (stderr, "\t        handle %p\n", hp->handle);
      fprintf (stderr, "\t          mime %p\n", hp->mime);
      fprintf (stderr, "\t    httpheader %p\n", hp->httpheader);
      fprintf (stderr, "\thttp200aliases %p\n", hp->http200aliases);
      fprintf (stderr, "\t     mail_rcpt %p\n", hp->mail_rcpt);
      fprintf (stderr, "\t         quote %p\n", hp->quote);
      fprintf (stderr, "\t     postquote %p\n", hp->postquote);
      fprintf (stderr, "\t      prequote %p\n", hp->prequote);
      fprintf (stderr, "\t       resolve %p\n", hp->resolve);
      fprintf (stderr, "\t telnetoptions %p\n", hp->telnetoptions);
      fprintf (stderr, "\t     transfers %d\n", hp->transfers);
      fflush (stderr);
    }

  return _scm_from_handle (hp);
}

/* Options that take a struct curl_blob, given in Scheme as a bytevector
   or 8-bit string.  */
static int
is_blob_option (CURLoption option)
{
  switch (option)
    {
    case CURLOPT_ISSUERCERT_BLOB:
    case CURLOPT_PROXY_ISSUERCERT_BLOB:
    case CURLOPT_SSLCERT_BLOB:
    case CURLOPT_PROXY_SSLCERT_BLOB:
    case CURLOPT_SSLKEY_BLOB:
    case CURLOPT_PROXY_SSLKEY_BLOB:
#if CURL_AT_LEAST_VERSION(7, 77, 0)
    case CURLOPT_CAINFO_BLOB:
    case CURLOPT_PROXY_CAINFO_BLOB:
#endif
      return 1;
    default:
      return 0;
    }
}

/* Note that curl now sends the LEN bytes at DATA, for the checks made
   by the size options.  */
static void
set_postdata (handle_post_t *c_handle, const uint8_t *data, size_t len,
              int copied)
{
  const uint8_t *nul = len > 0 ? memchr (data, '\0', len) : NULL;
  c_handle->postdata_set = 1;
  c_handle->postdata_copied = copied;
  c_handle->postdata_limit = len;
  c_handle->postdata_strlen = nul ? (size_t) (nul - data) : len;
}

static void
clear_postdata (handle_post_t *c_handle)
{
  c_handle->postdata_set = 0;
  c_handle->postdata_copied = 0;
  c_handle->postdata_limit = 0;
  c_handle->postdata_strlen = 0;
}

SCM DLL_PUBLIC
cl_easy_setopt (SCM handle, SCM option, SCM param, SCM big)
{
  handle_post_t *c_handle;
  CURLoption c_option;
  CURLcode code = CURLE_UNSUPPORTED_PROTOCOL;

  SCM_ASSERT (_scm_is_handle (handle), handle, SCM_ARG1, "curl-easy-setopt");
  SCM_ASSERT (scm_is_integer (option), option, SCM_ARG2, "curl-easy-setopt");

  c_handle = _scm_to_handle (handle);
  c_option = (CURLoption) scm_to_int (option);

  if (c_option == CURLOPT_POSTFIELDS)
    {
      if (_scm_can_convert_to_byte_data (param))
        {
          size_t len;
          uint8_t *m = _scm_convert_to_byte_data (param, &len);
          /* Empty data converts to NULL, but curl takes NULL postfields
             as none at all; keep a real buffer, so that postfields is
             non-NULL exactly while curl uses this handle's buffer.  */
          if (m == NULL)
            m = scm_calloc (1);
          free (c_handle->postfields);
          c_handle->postfields = m;
          curl_easy_setopt (c_handle->handle, CURLOPT_POSTFIELDSIZE_LARGE,
                            (curl_off_t) len);
          c_handle->postfieldsize = len;
          code = curl_easy_setopt (c_handle->handle, CURLOPT_POSTFIELDS, (char *) m);
          set_postdata (c_handle, m, len, 0);
        }
      else
        scm_misc_error ("curl-easy-setopt",
                        "CURLOPT_POSTFIELDS requires 8-bit string or bytevector data",
                        SCM_EOL);
    }
  else if (c_option == CURLOPT_COPYPOSTFIELDS)
    {
      if (_scm_can_convert_to_byte_data (param))
        {
          size_t len;
          uint8_t *m = _scm_convert_to_byte_data (param, &len);
          /* With the size set first, curl copies exactly LEN bytes, so
             binary data with NULs works.  */
          curl_easy_setopt (c_handle->handle, CURLOPT_POSTFIELDSIZE_LARGE,
                            (curl_off_t) len);
          code = curl_easy_setopt (c_handle->handle, CURLOPT_COPYPOSTFIELDS,
                                   m ? (char *) m : "");
          if (code == CURLE_OK)
            set_postdata (c_handle, m, len, 1);
          else
            {
              /* The copy failed, and curl still points at the previous
                 data, maybe the buffer freed below, with the size just
                 set.  Give it an empty body instead.  */
              curl_easy_setopt (c_handle->handle, CURLOPT_POSTFIELDSIZE_LARGE,
                                (curl_off_t) 0);
              curl_easy_setopt (c_handle->handle, CURLOPT_POSTFIELDS, "");
              set_postdata (c_handle, (const uint8_t *) "", 0, 0);
            }
          free (m);
          /* Curl no longer uses any buffer kept for CURLOPT_POSTFIELDS.  */
          free (c_handle->postfields);
          c_handle->postfields = NULL;
          c_handle->postfieldsize = 0;
        }
      else
        scm_misc_error ("curl-easy-setopt",
                        "CURLOPT_COPYPOSTFIELDS requires 8-bit string or bytevector data",
                        SCM_EOL);
    }
  else if (c_option == CURLOPT_HTTPHEADER)
    {
      if (_scm_can_convert_to_slist (param))
        {
          /* slists require special handling to free them properly, so
             they are stored with the Curl handle.  */
          struct curl_slist *sl = _scm_convert_to_slist (param);
          if (c_handle->httpheader)
            curl_slist_free_all (c_handle->httpheader);
          c_handle->httpheader = sl;
          code = curl_easy_setopt (c_handle->handle, CURLOPT_HTTPHEADER, sl);
        }
      else
        scm_misc_error ("curl-easy-setopt",
                        "CURLOPT_HTTPHEADER requires a list of strings",
                        SCM_EOL);
    }
  else if (is_blob_option (c_option))
    {
      if (_scm_can_convert_to_byte_data (param))
        {
          size_t len;
          uint8_t *m = _scm_convert_to_byte_data (param, &len);
          if (len == 0)
            /* An empty bytevector or string clears the option.  libcurl
               only accepts NULL for that: newer versions reject a blob
               of length 0 with CURLE_BAD_FUNCTION_ARGUMENT.  */
            code = curl_easy_setopt (c_handle->handle, c_option,
                                     (struct curl_blob *) NULL);
          else
            {
              /* CURL_BLOB_COPY makes curl copy the data, so it can be
                 freed here.  */
              struct curl_blob blob;
              blob.data = m;
              blob.len = len;
              blob.flags = CURL_BLOB_COPY;
              code = curl_easy_setopt (c_handle->handle, c_option, &blob);
            }
          free (m);
        }
      else
        scm_misc_error ("curl-easy-setopt",
                        "this option requires a bytevector or an 8-bit string",
                        SCM_EOL);
    }
  else if (c_option == CURLOPT_MIMEPOST)
    {
      /* Checked by option rather than by argument type, because an
         empty form, '(), would also pass as a list of strings.  */
      if (_scm_can_convert_to_mime (param))
        {
          /* An empty form gives NULL, which clears the form.  */
          curl_mime *mime = _scm_convert_to_mime (param, c_handle->handle);
          code = curl_easy_setopt (c_handle->handle, CURLOPT_MIMEPOST, mime);
          if (code == CURLE_OK)
            {
              /* Setting the new form detached the old one.  */
              curl_mime_free (c_handle->mime);
              c_handle->mime = mime;
            }
          else
            curl_mime_free (mime);
        }
      else
        scm_misc_error ("curl-easy-setopt",
                        "CURLOPT_MIMEPOST requires a list of form fields",
                        SCM_EOL);
    }
  else if ((c_option == CURLOPT_POSTFIELDSIZE
            || c_option == CURLOPT_POSTFIELDSIZE_LARGE)
           && c_handle->postdata_set && scm_is_integer (param))
    {
      /* Curl sends the data given with postfields, from this handle's
         buffer, or with copypostfields, from its own copy.  Neither has
         a terminating NUL, so a size of -1, which asks curl to use
         strlen, would read past it, and a larger size would make curl
         send the memory after the buffer, or drop its copy and read the
         body from stdin.  So -1 becomes the length up to the first NUL,
         and a larger size is refused.  */
      int64_t size = scm_to_int64 (param);
      if (size == -1)
        size = (int64_t) (c_handle->postdata_strlen < c_handle->postdata_limit
                          ? c_handle->postdata_strlen
                          : c_handle->postdata_limit);
      else if (size > (int64_t) c_handle->postdata_limit)
        scm_misc_error ("curl-easy-setopt",
                        "size ~A is larger than the ~A bytes of postfields",
                        scm_list_2 (param,
                                    scm_from_size_t (c_handle->postdata_limit)));
      /* A size below -1 is passed on, for curl to reject.  */
      code = curl_easy_setopt (c_handle->handle, CURLOPT_POSTFIELDSIZE_LARGE,
                               (curl_off_t) size);
      if (code == CURLE_OK && c_handle->postdata_copied)
        c_handle->postdata_limit = (size_t) size;
    }
  else if (scm_is_integer (param))
    {
      if (scm_is_true (big))
        code = curl_easy_setopt (c_handle->handle, c_option,
                                 (curl_off_t) scm_to_int64 (param));
      else
        code = curl_easy_setopt (c_handle->handle, c_option, scm_to_long (param));
    }
  else if (scm_is_string (param))
    {
      /* Strings are copied by curl, so they can be freed here. */
      char *str;
      str = scm_to_locale_string (param);
      code = curl_easy_setopt (c_handle->handle, c_option, str);
      free (str);
    }
  else if (_scm_can_convert_to_slist (param))
    {
      /* slists require special handling to free them properly, so
         they are stored with the Curl handle.  */
      struct curl_slist *sl = _scm_convert_to_slist (param);
      int ok = 1;
      if (c_option == CURLOPT_HTTP200ALIASES)
        {
          if (c_handle->http200aliases)
            curl_slist_free_all (c_handle->http200aliases);
          c_handle->http200aliases = sl;
        }
      else if (c_option == CURLOPT_MAIL_RCPT)
        {
          if (c_handle->mail_rcpt)
            curl_slist_free_all (c_handle->mail_rcpt);
          c_handle->mail_rcpt = sl;
        }
      else if (c_option == CURLOPT_QUOTE)
        {
          if (c_handle->quote)
            curl_slist_free_all (c_handle->quote);
          c_handle->quote = sl;
        }
      else if (c_option == CURLOPT_POSTQUOTE)
        {
          if (c_handle->postquote)
            curl_slist_free_all (c_handle->postquote);
          c_handle->postquote = sl;
        }
      else if (c_option == CURLOPT_PREQUOTE)
        {
          if (c_handle->prequote)
            curl_slist_free_all (c_handle->prequote);
          c_handle->prequote = sl;
        }
      else if (c_option == CURLOPT_RESOLVE)
        {
          if (c_handle->resolve)
            curl_slist_free_all (c_handle->resolve);
          c_handle->resolve = sl;
        }
      else if (c_option == CURLOPT_TELNETOPTIONS)
        {
          if (c_handle->telnetoptions)
            curl_slist_free_all (c_handle->telnetoptions);
          c_handle->telnetoptions = sl;
        }
      else if (c_option == CURLOPT_PROXYHEADER)
        {
          if (c_handle->proxyheader)
            curl_slist_free_all (c_handle->proxyheader);
          c_handle->proxyheader = sl;
        }
      else if (c_option == CURLOPT_RTSPHEADER)
        {
          if (c_handle->rtspheader)
            curl_slist_free_all (c_handle->rtspheader);
          c_handle->rtspheader = sl;
        }
      else if (c_option == CURLOPT_CONNECT_TO)
        {
          if (c_handle->connect_to)
            curl_slist_free_all (c_handle->connect_to);
          c_handle->connect_to = sl;
        }
      else
        {
          // Bad slist option.  Nothing took ownership of SL.
          curl_slist_free_all (sl);
          ok = 0;
        }
      if (ok)
        code = curl_easy_setopt (c_handle->handle, c_option, sl);
      else
        scm_misc_error ("curl-easy-setopt",
                        "this option does not accept a list of strings",
                        SCM_EOL);
    }
  else if (scm_is_true (scm_input_port_p (param)))
    {
      if (c_option == CURLOPT_READDATA)
        {
          c_handle->readport = param;
          curl_easy_setopt (c_handle->handle, CURLOPT_READFUNCTION, read_callback);
          code = curl_easy_setopt (c_handle->handle, CURLOPT_READDATA, c_handle);
        }
      else
        scm_misc_error ("curl-easy-setopt",
                        "this option does not accept a port",
                        SCM_EOL);
    }
  else
    scm_misc_error ("curl-easy-setopt",
                    "unimplemented option type",
                    SCM_EOL);
  if (code != CURLE_OK)
    {
      record_error (code);
      scm_misc_error ("curl-easy-setopt", "~A",
                      scm_list_1 (scm_from_locale_string
                                  (curl_easy_strerror (code))));
    }

  return SCM_UNSPECIFIED;
}

static void
free_slist (void *sl)
{
  curl_slist_free_all ((struct curl_slist *) sl);
}

/* Every CURLINFO value carries the type of its result in its high bits.
   Reading a result into a variable of another type would let curl write
   past it, for example 8 bytes of a curl_off_t into a 32-bit long, so
   refuse an option filed under the wrong type below.  */
static void
check_info_type (CURLINFO option, int type)
{
  if ((option & CURLINFO_TYPEMASK) != type)
    scm_misc_error ("curl-easy-getinfo",
                    "internal error: getinfo option ~A has another result type",
                    scm_list_1 (scm_from_int ((int) option)));
}

SCM DLL_PUBLIC
cl_easy_getinfo (SCM handle, SCM option)
{
  handle_post_t *c_handle;
  CURLoption c_option;
  CURLcode code = CURLE_UNSUPPORTED_PROTOCOL;

  SCM_ASSERT (_scm_is_handle (handle), handle, SCM_ARG1, "curl-easy-getinfo");
  SCM_ASSERT (scm_is_integer (option), option, SCM_ARG2, "curl-easy-getinfo");

  c_handle = _scm_to_handle (handle);
  c_option = (CURLoption) scm_to_int (option);

  if (c_handle->transfers < 1)
    scm_misc_error ("curl-easy-getinfo",
                    "cannot retrieve information before performing an operation",
                    SCM_EOL);

  if (c_option == CURLINFO_ACTIVESOCKET)
    {
      curl_socket_t c_sockfd;
      code = curl_easy_getinfo(c_handle->handle, c_option, &c_sockfd);
      if (code == CURLE_OK && c_sockfd != CURL_SOCKET_BAD)
        {
#ifdef _WIN32
          /* SOCKET is a pointer-sized unsigned integer (64 bits on
             64-bit Windows).  */
          return scm_from_uintptr_t ((uintptr_t) c_sockfd);
#else
          return scm_from_int (c_sockfd);
#endif
        }
      else
        {
          record_error (code);
          return SCM_BOOL_F;
        }
    }
  else if ((c_option == CURLINFO_APPCONNECT_TIME_T)
           || (c_option == CURLINFO_CONNECT_TIME_T)
#if CURL_AT_LEAST_VERSION(8, 2, 0)
           || (c_option == CURLINFO_CONN_ID)
#endif
           || (c_option == CURLINFO_CONTENT_LENGTH_DOWNLOAD_T)
           || (c_option == CURLINFO_CONTENT_LENGTH_UPLOAD_T)
#if CURL_AT_LEAST_VERSION(8, 11, 0)
           || (c_option == CURLINFO_EARLYDATA_SENT_T)
#endif
           || (c_option == CURLINFO_FILETIME_T)
           || (c_option == CURLINFO_NAMELOOKUP_TIME_T)
#if CURL_AT_LEAST_VERSION(8, 10, 0)
           || (c_option == CURLINFO_POSTTRANSFER_TIME_T)
#endif
           || (c_option == CURLINFO_PRETRANSFER_TIME_T)
#if CURL_AT_LEAST_VERSION(8, 6, 0)
           || (c_option == CURLINFO_QUEUE_TIME_T)
#endif
           || (c_option == CURLINFO_REDIRECT_TIME_T)
           || (c_option == CURLINFO_RETRY_AFTER)
           || (c_option == CURLINFO_SIZE_DOWNLOAD_T)
           || (c_option == CURLINFO_SIZE_UPLOAD_T)
           || (c_option == CURLINFO_SPEED_DOWNLOAD_T)
           || (c_option == CURLINFO_SPEED_UPLOAD_T)
           || (c_option == CURLINFO_STARTTRANSFER_TIME_T)
           || (c_option == CURLINFO_TOTAL_TIME_T)
#if CURL_AT_LEAST_VERSION(8, 2, 0)
           || (c_option == CURLINFO_XFER_ID)
#endif
           )
    {
      curl_off_t c_val;
      check_info_type (c_option, CURLINFO_OFF_T);
      code = curl_easy_getinfo (c_handle->handle, c_option, &c_val);
      if (code == CURLE_OK)
        return scm_from_int64 ((int64_t) c_val);
      else
        {
          record_error (code);
          return SCM_BOOL_F;
        }
    }
  else if ((c_option == CURLINFO_CONDITION_UNMET)
           || (c_option == CURLINFO_FILETIME)
           || (c_option == CURLINFO_HEADER_SIZE)
           || (c_option == CURLINFO_HTTPAUTH_AVAIL)
#if CURL_AT_LEAST_VERSION(8, 12, 0)
           || (c_option == CURLINFO_HTTPAUTH_USED)
#endif
           || (c_option == CURLINFO_HTTP_CONNECTCODE)
           || (c_option == CURLINFO_HTTP_VERSION)
           || (c_option == CURLINFO_LOCAL_PORT)
           || (c_option == CURLINFO_NUM_CONNECTS)
           || (c_option == CURLINFO_OS_ERRNO)
           || (c_option == CURLINFO_PRIMARY_PORT)
           || (c_option == CURLINFO_PROXYAUTH_AVAIL)
#if CURL_AT_LEAST_VERSION(8, 12, 0)
           || (c_option == CURLINFO_PROXYAUTH_USED)
#endif
           || (c_option == CURLINFO_PROXY_ERROR)
           || (c_option == CURLINFO_PROXY_SSL_VERIFYRESULT)
           || (c_option == CURLINFO_REDIRECT_COUNT)
           || (c_option == CURLINFO_REQUEST_SIZE)
           || (c_option == CURLINFO_RESPONSE_CODE)
           || (c_option == CURLINFO_RTSP_CLIENT_CSEQ)
           || (c_option == CURLINFO_RTSP_CSEQ_RECV)
           || (c_option == CURLINFO_RTSP_SERVER_CSEQ)
           || (c_option == CURLINFO_SSL_VERIFYRESULT)
#if CURL_AT_LEAST_VERSION(8, 7, 0)
           || (c_option == CURLINFO_USED_PROXY)
#endif
           )
    {
      long c_val;
      check_info_type (c_option, CURLINFO_LONG);
      code = curl_easy_getinfo (c_handle->handle, c_option, &c_val);
      if (code == CURLE_OK)
        return scm_from_long(c_val);
      else
        {
          record_error (code);
          return SCM_BOOL_F;
        }
    }
  else if ((c_option == CURLINFO_COOKIELIST)
           || (c_option == CURLINFO_SSL_ENGINES))
    {
      struct curl_slist *c_cookies;
      code = curl_easy_getinfo (c_handle->handle, c_option, &c_cookies);
      if (code == CURLE_OK)
        {
          struct curl_slist *c_each;
          SCM lst = SCM_EOL;
          c_each = c_cookies;

          /* scm_from_utf8_string throws on invalid UTF-8, so free the
             list on any exit, not just the normal one.  */
          scm_dynwind_begin (0);
          scm_dynwind_unwind_handler (free_slist, c_cookies,
                                      SCM_F_WIND_EXPLICITLY);
          while (c_each)
            {
              lst = scm_cons (scm_from_utf8_string (c_each->data), lst);
              c_each = c_each->next;
            }
          scm_dynwind_end ();
          return scm_reverse(lst);
        }
      else
        {
          record_error (code);
          return SCM_BOOL_F;
        }
    }
  else if (0
#if CURL_AT_LEAST_VERSION(7, 84, 0)
	   || (c_option == CURLINFO_CAINFO)
#endif
#if CURL_AT_LEAST_VERSION(7, 84, 0)
           || (c_option == CURLINFO_CAPATH)
#endif
           || (c_option == CURLINFO_CONTENT_TYPE)
           || (c_option == CURLINFO_EFFECTIVE_METHOD)
           || (c_option == CURLINFO_EFFECTIVE_URL)
           || (c_option == CURLINFO_FTP_ENTRY_PATH)
           || (c_option == CURLINFO_LOCAL_IP)
           || (c_option == CURLINFO_PRIMARY_IP)
           || (c_option == CURLINFO_REDIRECT_URL)
           || (c_option == CURLINFO_REFERER)
           || (c_option == CURLINFO_RTSP_SESSION_ID)
           || (c_option == CURLINFO_SCHEME)
           )
    {
      char *c_str = NULL;
      code = curl_easy_getinfo (c_handle->handle, c_option, &c_str);
      if (code == CURLE_OK)
        {
          if (c_str == NULL)
            return scm_from_utf8_string ("");
          return scm_from_utf8_string (c_str);
        }
      else
        {
          record_error (code);
          return SCM_BOOL_F;
        }
    }
  else if (c_option == CURLINFO_CERTINFO)
    {
      /* A list with one element per certificate in the server's chain,
         each a list of "name:value" strings.  Needs the certinfo option
         set before the transfer; the list is empty otherwise.  */
      struct curl_certinfo *c_info = NULL;
      code = curl_easy_getinfo (c_handle->handle, c_option, &c_info);
      if (code == CURLE_OK)
        {
          SCM certs = SCM_EOL;
          if (c_info != NULL)
            for (int i = c_info->num_of_certs - 1; i >= 0; i --)
              {
                SCM fields = SCM_EOL;
                for (struct curl_slist *p = c_info->certinfo[i]; p; p = p->next)
                  fields = scm_cons (scm_from_latin1_string (p->data), fields);
                certs = scm_cons (scm_reverse (fields), certs);
              }
          return certs;
        }
      else
        {
          record_error (code);
          return SCM_BOOL_F;
        }
    }
  else if ((c_option == CURLINFO_APPCONNECT_TIME)
           || (c_option == CURLINFO_CONNECT_TIME)
           || (c_option == CURLINFO_NAMELOOKUP_TIME)
           || (c_option == CURLINFO_PRETRANSFER_TIME)
           || (c_option == CURLINFO_STARTTRANSFER_TIME)
           || (c_option == CURLINFO_REDIRECT_TIME)
           || (c_option == CURLINFO_TOTAL_TIME)
           )
    {
      double c_val;
      code = curl_easy_getinfo (c_handle->handle, c_option, &c_val);
      if (code == CURLE_OK)
        return scm_from_double (c_val);
      else
        {
          record_error (code);
          return SCM_BOOL_F;
        }
    }
  else
    scm_misc_error ("curl-easy-getinfo",
                    "unimplemented option type",
                    SCM_EOL);
  return SCM_BOOL_F;
}


static void
free_recv_buffer (void *data)
{
  struct recv_buffer *buf = data;
  free (buf->data);
  buf->data = NULL;
  buf->len = buf->cap = 0;
}

/* Received bytes become a string with one character per byte
   (ISO-8859-1), or a bytevector.  */
static SCM
recv_buffer_to_scm (struct recv_buffer *buf, int bytevector)
{
  if (bytevector)
    {
      SCM bv = scm_c_make_bytevector (buf->len);
      if (buf->len > 0)
        memcpy (SCM_BYTEVECTOR_CONTENTS (bv), buf->data, buf->len);
      return bv;
    }
  return scm_from_latin1_stringn (buf->len > 0 ? buf->data : "", buf->len);
}

SCM DLL_PUBLIC
cl_easy_perform (SCM handle, SCM bvflag, SCM headerflag)
{
  handle_post_t *c_handle;
  CURLcode status;
  struct recv_buffer body = { NULL, 0, 0 };
  struct recv_buffer header = { NULL, 0, 0 };
  SCM result;

  SCM_ASSERT (_scm_is_handle (handle), handle, SCM_ARG1, "%curl-easy-perform");

  c_handle = _scm_to_handle (handle);
  c_handle->pending_exception = SCM_BOOL_F;

  /* The buffers are freed however this procedure exits.  */
  scm_dynwind_begin (0);
  scm_dynwind_unwind_handler (free_recv_buffer, &body, SCM_F_WIND_EXPLICITLY);
  scm_dynwind_unwind_handler (free_recv_buffer, &header,
                              SCM_F_WIND_EXPLICITLY);

  if (scm_is_true (headerflag))
  {
    curl_easy_setopt (c_handle->handle, CURLOPT_HEADERFUNCTION, write_callback);
    curl_easy_setopt (c_handle->handle, CURLOPT_HEADERDATA, &header);
  }
  else
  {
    /* No header callback: headers are dropped.  */
    curl_easy_setopt (c_handle->handle, CURLOPT_HEADERFUNCTION, NULL);
    curl_easy_setopt (c_handle->handle, CURLOPT_HEADERDATA, NULL);
  }

  curl_easy_setopt (c_handle->handle, CURLOPT_WRITEFUNCTION, write_callback);
  curl_easy_setopt (c_handle->handle, CURLOPT_WRITEDATA, &body);
  curl_easy_setopt (c_handle->handle, CURLOPT_ERRORBUFFER, error_string);

  status = curl_easy_perform (c_handle->handle);

  /* HEADERDATA and WRITEDATA point at BODY and HEADER, in this frame;
     clear them before this procedure can return or throw.  */
  clear_transfer_callbacks (c_handle->handle);

  /* ERRORBUFFER points at this thread's error_string.  Clear it, so that
     curl never writes there from a later call made on another thread
     (by which time this thread may have exited).  */
  curl_easy_setopt (c_handle->handle, CURLOPT_ERRORBUFFER, NULL);

  /* Count failed transfers too: getinfo is still meaningful after one
     (e.g. CURLINFO_OS_ERRNO, CURLINFO_RESPONSE_CODE).  */
  if (c_handle->transfers < INT_MAX)
    c_handle->transfers ++;

  /* Rethrow any Scheme error caught inside read_callback, now that curl
     has returned normally.  */
  if (scm_is_true (c_handle->pending_exception))
    {
      SCM exc = c_handle->pending_exception;
      c_handle->pending_exception = SCM_BOOL_F;
      record_transfer_error (status);
      scm_throw (scm_car (exc), scm_cdr (exc));
    }

  if (status != CURLE_OK)
    {
      record_transfer_error (status);
      result = SCM_BOOL_F;
    }
  else if (scm_is_true (headerflag))
    result = scm_list_2 (recv_buffer_to_scm (&header, 0),
                         recv_buffer_to_scm (&body, scm_is_true (bvflag)));
  else
    result = recv_buffer_to_scm (&body, scm_is_true (bvflag));

  scm_dynwind_end ();
  return result;
}

/* This callback function collects the data passed by libcurl.  It runs
   no Scheme code, so it cannot throw.  */
static size_t
write_callback (void *ptr, size_t size, size_t nmemb, void *userdata)
{
  struct recv_buffer *buf = (struct recv_buffer *) userdata;
  size_t length = size * nmemb;

  if (length > SIZE_MAX - buf->len)
    return 0;                   /* Makes curl abort with CURLE_WRITE_ERROR.  */
  if (buf->len + length > buf->cap)
    {
      /* Grow geometrically, so the total copying stays linear.  */
      size_t cap = buf->cap ? buf->cap : 16384;
      char *data;
      while (cap < buf->len + length)
        cap = (cap > SIZE_MAX / 2) ? buf->len + length : cap * 2;
      data = realloc (buf->data, cap);
      if (data == NULL)
        return 0;
      buf->data = data;
      buf->cap = cap;
    }
  memcpy (buf->data + buf->len, ptr, length);
  buf->len += length;
  return length;
}

struct read_args
{
  handle_post_t *hp;
  void *ptr;
  size_t length;
  size_t result;                /* Bytes read, or CURL_READFUNC_ABORT.  */
};

static SCM
read_callback_body (void *data)
{
  struct read_args *args = data;
  return scm_from_size_t (scm_c_read (args->hp->readport, args->ptr,
                                      args->length));
}

/* Read from the port, in Guile mode.  */
static void *
read_callback_in_guile (void *data)
{
  struct read_args *args = data;
  SCM ret = scm_c_catch (SCM_BOOL_T,
                         read_callback_body, args,
                         store_exception_handler,
                         &args->hp->pending_exception,
                         NULL, NULL);
  args->result = scm_is_false (ret) ? CURL_READFUNC_ABORT : scm_to_size_t (ret);
  return NULL;
}

/* This callback function sends some data from a port over to curl.  */
static size_t
read_callback (void *ptr, size_t size, size_t nmemb, void *userdata)
{
  struct read_args args;

  args.hp = (handle_post_t *) userdata;
  args.ptr = ptr;
  args.length = size * nmemb;

  /* curl-easy-perform-to-fd runs the transfer outside Guile mode.  */
  if (args.hp->outside_guile)
    scm_with_guile (read_callback_in_guile, &args);
  else
    read_callback_in_guile (&args);
  return args.result;
}

/* Streaming a response to a file descriptor.  The transfer runs outside
   Guile mode, so that other threads, and the garbage collector, are not
   held up by a long download; the callbacks below must not use Guile
   (read_callback re-enters it when uploading from a port).  */

struct fd_transfer
{
  handle_post_t *handle;
  int fd;
  int use_offset;
  off_t offset;
  curl_off_t written;
  CURLcode status;
};

static void *
perform_fd_transfer (void *userdata)
{
  struct fd_transfer *transfer = userdata;
  transfer->status = curl_easy_perform (transfer->handle->handle);
  return NULL;
}

static size_t
fd_write_callback (void *ptr, size_t size, size_t nmemb, void *userdata)
{
  struct fd_transfer *transfer = userdata;
  size_t length = size * nmemb;
  size_t done = 0;

  while (done < length)
    {
      ssize_t written;
#ifdef HAVE_PWRITE
      if (transfer->use_offset)
        written = pwrite (transfer->fd, (char *) ptr + done, length - done,
                          transfer->offset + transfer->written);
      else
#endif
        written = write (transfer->fd, (char *) ptr + done, length - done);
      if (written < 0 && errno == EINTR)
        continue;
      if (written <= 0)
        {
          transfer->handle->write_errno = (written == 0) ? EIO : errno;
          return 0;           /* Makes curl abort with CURLE_WRITE_ERROR.  */
        }
      done += (size_t) written;
      transfer->written += written;
    }
  return length;
}

static int
transfer_progress_callback (void *userdata, curl_off_t dltotal,
                            curl_off_t dlnow, curl_off_t ultotal,
                            curl_off_t ulnow)
{
  handle_post_t *handle = userdata;
  (void) ultotal;
  (void) ulnow;
  atomic_store (&handle->dlnow, dlnow);
  atomic_store (&handle->dltotal, dltotal);
  /* Nonzero makes curl abort with CURLE_ABORTED_BY_CALLBACK.  */
  return atomic_load (&handle->cancel) != 0;
}

SCM DLL_PUBLIC
cl_easy_perform_to_fd (SCM handle, SCM fd, SCM offset)
{
  handle_post_t *c_handle;
  struct fd_transfer transfer = { 0 };

  SCM_ASSERT (_scm_is_handle (handle), handle, SCM_ARG1,
              "curl-easy-perform-to-fd");
  SCM_ASSERT (scm_is_integer (fd), fd, SCM_ARG2, "curl-easy-perform-to-fd");
  SCM_ASSERT (scm_is_false (offset) || scm_is_integer (offset), offset,
              SCM_ARG3, "curl-easy-perform-to-fd");

  c_handle = _scm_to_handle (handle);
  transfer.handle = c_handle;
  transfer.fd = scm_to_int (fd);
  if (scm_is_true (offset))
    {
#ifdef HAVE_PWRITE
      int64_t value = scm_to_int64 (offset);
      SCM_ASSERT (value >= 0, offset, SCM_ARG3, "curl-easy-perform-to-fd");
      transfer.use_offset = 1;
      transfer.offset = (off_t) value;
#else
      scm_misc_error ("curl-easy-perform-to-fd",
                      "writing at an offset is not supported on this platform",
                      SCM_EOL);
#endif
    }

  c_handle->write_errno = 0;
  c_handle->pending_exception = SCM_BOOL_F;
  atomic_store (&c_handle->dlnow, 0);
  atomic_store (&c_handle->dltotal, 0);
  atomic_store (&c_handle->cancel, 0);
  curl_easy_setopt (c_handle->handle, CURLOPT_HEADERFUNCTION, NULL);
  curl_easy_setopt (c_handle->handle, CURLOPT_HEADERDATA, NULL);
  curl_easy_setopt (c_handle->handle, CURLOPT_NOPROGRESS, 0L);
  curl_easy_setopt (c_handle->handle, CURLOPT_XFERINFOFUNCTION,
                    transfer_progress_callback);
  curl_easy_setopt (c_handle->handle, CURLOPT_XFERINFODATA, c_handle);
  curl_easy_setopt (c_handle->handle, CURLOPT_WRITEFUNCTION, fd_write_callback);
  curl_easy_setopt (c_handle->handle, CURLOPT_WRITEDATA, &transfer);
  curl_easy_setopt (c_handle->handle, CURLOPT_ERRORBUFFER, error_string);

  c_handle->outside_guile = 1;
  scm_without_guile (perform_fd_transfer, &transfer);
  c_handle->outside_guile = 0;

  /* Undo the settings that only this transfer should use: in particular
     the progress callback, so that a cancel request cannot abort a later
     curl-easy-perform, and the pointers to TRANSFER and this thread's
     error buffer.  */
  curl_easy_setopt (c_handle->handle, CURLOPT_NOPROGRESS, 1L);
  curl_easy_setopt (c_handle->handle, CURLOPT_XFERINFOFUNCTION, NULL);
  curl_easy_setopt (c_handle->handle, CURLOPT_XFERINFODATA, NULL);
  clear_transfer_callbacks (c_handle->handle);
  curl_easy_setopt (c_handle->handle, CURLOPT_ERRORBUFFER, NULL);

  if (c_handle->transfers < INT_MAX)
    c_handle->transfers ++;

  /* Rethrow any Scheme error caught inside read_callback.  */
  if (scm_is_true (c_handle->pending_exception))
    {
      SCM exc = c_handle->pending_exception;
      c_handle->pending_exception = SCM_BOOL_F;
      record_transfer_error (transfer.status);
      scm_throw (scm_car (exc), scm_cdr (exc));
    }

  if (transfer.status != CURLE_OK)
    {
      record_transfer_error (transfer.status);
      if (c_handle->write_errno)
        snprintf (error_string, sizeof error_string,
                  "write failed: %s", strerror (c_handle->write_errno));
      return SCM_BOOL_F;
    }
  return scm_from_int64 ((int64_t) transfer.written);
}

SCM DLL_PUBLIC
cl_easy_progress (SCM handle)
{
  handle_post_t *c_handle;

  SCM_ASSERT (_scm_is_handle (handle), handle, SCM_ARG1, "curl-easy-progress");
  c_handle = _scm_to_handle (handle);
  return scm_cons (scm_from_int64 ((int64_t) atomic_load (&c_handle->dlnow)),
                   scm_from_int64 ((int64_t) atomic_load (&c_handle->dltotal)));
}

SCM DLL_PUBLIC
cl_easy_cancel (SCM handle)
{
  handle_post_t *c_handle;

  SCM_ASSERT (_scm_is_handle (handle), handle, SCM_ARG1, "curl-easy-cancel!");
  c_handle = _scm_to_handle (handle);
  atomic_store (&c_handle->cancel, 1);
  return SCM_UNSPECIFIED;
}


/* Raw connections, after a transfer with the connect-only option.
   Based on the draft in spk121/guile-curl#15.  */

SCM DLL_PUBLIC
cl_easy_send (SCM handle, SCM data)
{
  handle_post_t *c_handle;
  CURLcode code;
  const void *buffer;
  size_t buffer_len;
  size_t sent = 0;
  char *str = NULL;

  SCM_ASSERT (_scm_is_handle (handle), handle, SCM_ARG1, "curl-easy-send");
  c_handle = _scm_to_handle (handle);

  if (scm_is_string (data))
    buffer = str = scm_to_utf8_stringn (data, &buffer_len);
  else if (scm_is_bytevector (data))
    {
      buffer = SCM_BYTEVECTOR_CONTENTS (data);
      buffer_len = SCM_BYTEVECTOR_LENGTH (data);
    }
  else
    scm_wrong_type_arg_msg ("curl-easy-send", SCM_ARG2, data,
                            "string or bytevector");

  code = curl_easy_send (c_handle->handle, buffer, buffer_len, &sent);
  free (str);
  if (code != CURLE_OK)
    {
      record_error (code);
      return SCM_BOOL_F;
    }
  return scm_from_size_t (sent);
}

SCM DLL_PUBLIC
cl_easy_receive (SCM handle, SCM max_bytes)
{
  handle_post_t *c_handle;
  CURLcode code;
  size_t max_len;
  size_t n = 0;
  unsigned char *buf;
  SCM out;

  SCM_ASSERT (_scm_is_handle (handle), handle, SCM_ARG1, "curl-easy-receive");
  SCM_ASSERT (scm_is_integer (max_bytes), max_bytes, SCM_ARG2,
              "curl-easy-receive");
  c_handle = _scm_to_handle (handle);
  max_len = scm_to_size_t (max_bytes);
  if (max_len == 0)
    return scm_c_make_bytevector (0);

  buf = malloc (max_len);
  if (buf == NULL)
    scm_misc_error ("curl-easy-receive", "out of memory", SCM_EOL);
  code = curl_easy_recv (c_handle->handle, buf, max_len, &n);
  if (code != CURLE_OK)
    {
      free (buf);
      record_error (code);
      return SCM_BOOL_F;
    }
  out = scm_c_make_bytevector (n);
  memcpy (SCM_BYTEVECTOR_CONTENTS (out), buf, n);
  free (buf);
  return out;
}

/* Response headers of the most recent transfer (libcurl 7.83.0).  */

#if CURL_AT_LEAST_VERSION(7, 83, 0)
# define HAVE_CURL_HEADER_API 1
#endif

SCM DLL_PUBLIC
cl_easy_header (SCM handle, SCM name, SCM index)
{
  SCM_ASSERT (_scm_is_handle (handle), handle, SCM_ARG1, "curl-easy-header");
  SCM_ASSERT (scm_is_string (name), name, SCM_ARG2, "curl-easy-header");
  SCM_ASSERT (scm_is_integer (index), index, SCM_ARG3, "curl-easy-header");
#ifdef HAVE_CURL_HEADER_API
  {
    handle_post_t *c_handle = _scm_to_handle (handle);
    struct curl_header *h = NULL;
    CURLHcode rc;
    char *c_name = scm_to_locale_string (name);

    rc = curl_easy_header (c_handle->handle, c_name, scm_to_size_t (index),
                           CURLH_HEADER, -1, &h);
    free (c_name);
    if (rc == CURLHE_OK)
      return scm_from_latin1_string (h->value);
    if (rc == CURLHE_NOT_BUILT_IN)
      scm_misc_error ("curl-easy-header",
                      "libcurl was built without the header API", SCM_EOL);
    /* Missing header, bad index, or no headers yet.  */
    return SCM_BOOL_F;
  }
#else
  scm_misc_error ("curl-easy-header",
                  "this procedure requires libcurl 7.83.0 or later", SCM_EOL);
  return SCM_BOOL_F;
#endif
}

SCM DLL_PUBLIC
cl_easy_headers (SCM handle)
{
  SCM_ASSERT (_scm_is_handle (handle), handle, SCM_ARG1, "curl-easy-headers");
#ifdef HAVE_CURL_HEADER_API
  {
    handle_post_t *c_handle = _scm_to_handle (handle);
    struct curl_header *h = NULL;
    SCM lst = SCM_EOL;

    while ((h = curl_easy_nextheader (c_handle->handle, CURLH_HEADER, -1, h))
           != NULL)
      lst = scm_cons (scm_cons (scm_from_latin1_string (h->name),
                                scm_from_latin1_string (h->value)),
                      lst);
    return scm_reverse (lst);
  }
#else
  scm_misc_error ("curl-easy-headers",
                  "this procedure requires libcurl 7.83.0 or later", SCM_EOL);
  return SCM_BOOL_F;
#endif
}

SCM DLL_PUBLIC
cl_easy_upkeep (SCM handle)
{
  handle_post_t *c_handle;
  CURLcode code;

  SCM_ASSERT (_scm_is_handle (handle), handle, SCM_ARG1, "curl-easy-upkeep");
  c_handle = _scm_to_handle (handle);
  code = curl_easy_upkeep (c_handle->handle);
  if (code != CURLE_OK)
    {
      record_error (code);
      return SCM_BOOL_F;
    }
  return SCM_BOOL_T;
}

SCM DLL_PUBLIC
cl_easy_reset (SCM handle)
{
  handle_post_t *c_handle;

  SCM_ASSERT (_scm_is_handle (handle), handle, SCM_ARG1, "%curl-easy-reset");

  c_handle = _scm_to_handle (handle);

  curl_easy_reset (c_handle->handle);
  set_default_options (c_handle->handle);
  /* Curl no longer uses the postfields buffer, or any copied data.  */
  free (c_handle->postfields);
  c_handle->postfields = NULL;
  c_handle->postfieldsize = 0;
  clear_postdata (c_handle);
  c_handle->readport = SCM_BOOL_F;
  c_handle->pending_exception = SCM_BOOL_F;

  return SCM_UNSPECIFIED;
}

SCM DLL_PUBLIC
cl_easy_cleanup (SCM handle)
{
  SCM_ASSERT (_scm_is_handle (handle), handle, SCM_ARG1, "%curl-easy-cleanup");

  gc_free_handle (handle);

  return SCM_UNSPECIFIED;
}

SCM DLL_PUBLIC
cl_error_string ()
{
  return (scm_from_locale_string (error_string));
}

SCM DLL_PUBLIC
cl_error_code ()
{
  return scm_from_int ((int) error_code);
}

SCM DLL_PUBLIC
cl_guile_curl_version ()
{
  return scm_from_utf8_string (PACKAGE_VERSION);
}

/* The version of the libcurl that is loaded, which can differ from the
   one guile-curl was built with.  */
SCM DLL_PUBLIC
cl_curl_version ()
{
  return scm_from_locale_string (curl_version_info (CURLVERSION_NOW)->version);
}

SCM DLL_PUBLIC
cl_curl_version_full ()
{
  return scm_from_locale_string (curl_version ());
}

static void
print_slist (struct curl_slist *sl)
{
  struct curl_slist *p = sl;
  int i = 0;
  while (p != NULL)
    {
      fprintf (stderr, "\t\t%d: \"%s\"\n", i, p->data);
      i++;
      p = p->next;
    }
}

static void
print_mem (const void *data, long len)
{
  const unsigned char *bytes = data;
  long print_len = len;
  if (print_len > 40)
    print_len = 40;
  if (data == NULL || len == 0)
    {
      fprintf (stderr, "(nil)");
      return;
    }
  for (long i = 0; i < print_len; i ++)
    {
      /* isprint needs an unsigned char value (or EOF).  */
      unsigned char c = bytes[i];
      if (isprint (c))
        fprintf (stderr, "%c", c);
      else if (c < 32)
        fprintf (stderr, "^%c", c + 64);   /* Caret notation: 1 is ^A.  */
      else if (c == 127)
        fprintf (stderr, "^?");
      else
        fprintf (stderr, "\\x%02x", c);
    }
  if (print_len != len)
    fprintf (stderr, "...");
}

SCM DLL_PUBLIC
cl_dump_handle (SCM handle)
{
  handle_post_t *hp;

  SCM_ASSERT (_scm_is_handle (handle), handle, SCM_ARG1, "%curl-dump-handle");

  hp = _scm_to_handle (handle);
  fprintf (stderr, "<#handle %p>\n", hp);
  fprintf (stderr, "\t        handle %p\n", hp->handle);
  fprintf (stderr, "\t    postfields %p\n", hp->postfields);
  fprintf (stderr, "\t postfieldsize %zu\n", hp->postfieldsize);
  print_mem (hp->postfields, hp->postfieldsize);
  /* A curl_mime form is opaque, so only its address can be shown.  */
  fprintf (stderr, "\t          mime %p\n", hp->mime);
  fprintf (stderr, "\t    httpheader %p\n", hp->httpheader);
  print_slist (hp->httpheader);
  fprintf (stderr, "\thttp200aliases %p\n", hp->http200aliases);
  print_slist (hp->http200aliases);
  fprintf (stderr, "\t     mail_rcpt %p\n", hp->mail_rcpt);
  print_slist (hp->mail_rcpt);
  fprintf (stderr, "\t         quote %p\n", hp->quote);
  print_slist (hp->quote);
  fprintf (stderr, "\t     postquote %p\n", hp->postquote);
  print_slist (hp->postquote);
  fprintf (stderr, "\t      prequote %p\n", hp->prequote);
  print_slist (hp->prequote);
  fprintf (stderr, "\t       resolve %p\n", hp->resolve);
  print_slist (hp->resolve);
  fprintf (stderr, "\t telnetoptions %p\n", hp->telnetoptions);
  print_slist (hp->telnetoptions);
  fprintf (stderr, "\t   proxyheader %p\n", hp->proxyheader);
  print_slist (hp->proxyheader);
  fprintf (stderr, "\t    rtspheader %p\n", hp->rtspheader);
  print_slist (hp->rtspheader);
  fprintf (stderr, "\t    connect_to %p\n", hp->connect_to);
  print_slist (hp->connect_to);
  fflush (stderr);

  return SCM_UNSPECIFIED;
}

void
cl_init_func ()
{
  static int first = 1;

  if (first)
    {
      scm_c_define_gsubr ("%curl-easy-init", 0, 0, 0, cl_easy_init);
      scm_c_define_gsubr ("%curl-easy-getinfo", 2, 0, 0, cl_easy_getinfo);
      scm_c_define_gsubr ("%curl-easy-setopt", 4, 0, 0, cl_easy_setopt);
      scm_c_define_gsubr ("%curl-easy-perform", 3, 0, 0, cl_easy_perform);
      scm_c_define_gsubr ("%curl-easy-perform-to-fd", 3, 0, 0,
                          cl_easy_perform_to_fd);
      scm_c_define_gsubr ("%curl-easy-progress", 1, 0, 0, cl_easy_progress);
      scm_c_define_gsubr ("%curl-easy-cancel!", 1, 0, 0, cl_easy_cancel);
      scm_c_define_gsubr ("%curl-easy-send", 2, 0, 0, cl_easy_send);
      scm_c_define_gsubr ("%curl-easy-receive", 2, 0, 0, cl_easy_receive);
      scm_c_define_gsubr ("%curl-easy-header", 3, 0, 0, cl_easy_header);
      scm_c_define_gsubr ("%curl-easy-headers", 1, 0, 0, cl_easy_headers);
      scm_c_define_gsubr ("%curl-easy-upkeep", 1, 0, 0, cl_easy_upkeep);
      scm_c_define_gsubr ("%curl-easy-cleanup", 1, 0, 0, cl_easy_cleanup);
      scm_c_define_gsubr ("%curl-easy-reset", 1, 0, 0, cl_easy_reset);
      scm_c_define_gsubr ("%curl-error-string", 0, 0, 0, cl_error_string);
      scm_c_define_gsubr ("%curl-error-code", 0, 0, 0, cl_error_code);
      scm_c_define_gsubr ("%guile-curl-version", 0, 0, 0,
                          cl_guile_curl_version);
      scm_c_define_gsubr ("%curl-version", 0, 0, 0, cl_curl_version);
      scm_c_define_gsubr ("%curl-version-full", 0, 0, 0, cl_curl_version_full);
      scm_c_define_gsubr ("%curl-dump-handle", 1, 0, 0, cl_dump_handle);

      first = 0;
    }
}
