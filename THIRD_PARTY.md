# Third-party notices

## ios_system / a-Shell command frameworks

This app embeds prebuilt XCFrameworks from
[ios_system](https://github.com/holzschu/ios_system) v3.0.6:

- ios_system.xcframework
- files.xcframework
- shell.xcframework
- text.xcframework
- awk.xcframework
- tar.xcframework

Copyright © Nicolas Holzschuch and contributors.
Licensed under the BSD 3-Clause License.

The frameworks are used unmodified. The command dictionary files
(`commandDictionary.plist`, `extraCommandsDictionary.plist`) are also from
ios_system.

BSD 3-Clause License text:

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its contributors
   may be used to endorse or promote products derived from this software
   without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

## libgit2

The app links the prebuilt `lg2.xcframework` from
[holzschu/libgit2](https://github.com/holzschu/libgit2), built from
[libgit2](https://libgit2.org/).

libgit2 is licensed under GPL-2.0 with a linking exception. The exception
allows linking libgit2 with independent modules and distributing the result
under terms of your choice. Source: https://github.com/libgit2/libgit2/blob/main/COPYING

## CPython

The app embeds a custom all-static build of CPython 3.13.18 (`python-ios-static-3.13.18-6`,
81 stdlib extension modules compiled into `libpython`) based on
[Python-Apple-support](https://github.com/beeware/Python-Apple-support)
(BeeWare), release `3.13-b20`.

Python is licensed under the Python Software Foundation License Version 2.
Source: https://docs.python.org/3/license.html

The runtime statically links bzip2 1.0.8-2 (BSD-like), xz 5.6.4-2 (0BSD/LGPL/GPL),
mpdecimal 4.0.0-2 (BSD-2-Clause), libffi 3.4.7-2 (MIT), expat (MIT), zlib (zlib License),
and OpenSSL 3.5.10-1 (Apache License 2.0).

## Mozilla CA bundle

`Resources/cacert.pem` is the Mozilla root certificate bundle published by the
curl project (https://curl.se/ca/cacert.pem), extracted from the Mozilla
Network Security Services store. It gives Python's `ssl` module its trust
anchors on iOS, where the system roots cannot be enumerated.

License: Mozilla Public License 2.0 (https://www.mozilla.org/MPL/2.0/).

## BoringSSL

Statically linked into the app with the symbol prefix `OCMBoring`. Built
by `scripts/build_boringssl_ios.sh` from
[boringssl.googlesource.com/boringssl](https://boringssl.googlesource.com/boringssl)
at commit `629a0ef2e705964bde48ff804ea286a1fd677169`.

Copyright (c) Google Inc.
Licensed under the Apache License, Version 2.0.
Source: https://github.com/google/boringssl/blob/main/LICENSE
(The Go-licensed TLS test code is not part of libcrypto/libssl.)

## OpenSSL / libssh2

Prebuilt XCFrameworks from
[holzschu/openssl-apple](https://github.com/holzschu/openssl-apple) and
[holzschu/libssh2-apple](https://github.com/holzschu/libssh2-apple).

- OpenSSL 1.1.1w — OpenSSL License and original SSLeay license.
  OpenSSL 1.1.1 is end-of-life upstream.
  *This product includes software developed by the OpenSSL Project for use in the OpenSSL Toolkit (http://www.openssl.org/).*
  *This product includes cryptographic software written by Eric Young (eay@cryptsoft.com).*
- libssh2 1.11.0 — BSD 3-Clause.

## curl

Prebuilt `curl_ios.xcframework` from
[holzschu/ios_system](https://github.com/holzschu/ios_system), release v3.0.6
(SHA-256 `f9a74e005115aad3b51dd8daa2fb4727eb8425018805d7dd2973e598af65f968`):
curl 8.1.2, linked against the libssh2 and OpenSSL above. curl licence (MIT-like):
https://curl.se/docs/copyright.html — *Copyright (c) 1996 - 2023, Daniel Stenberg,
<daniel@haxx.se>, and many contributors, see the THANKS file.*
The maccatalyst slice and the dSYM files are not included.

## network_ios (nc, dig, host, ifconfig, nslookup, ping, telnet, whois)

Prebuilt `network_ios.xcframework` from
[holzschu/network_ios](https://github.com/holzschu/network_ios), release v0.3
(SHA-256 `9fe5f119b2d5568d2255e2540f36e76525bfbeaeda58f32f02592ca8d74f4178`):
Apple's BSD network commands — BSD 3-Clause, Copyright (c) Apple Inc. and contributors.
The dSYM files are not included.

## pip

[pip](https://pypi.org/project/pip/26.3.1/) 26.3.1, the pure-Python wheel
`pip-26.3.1-py3-none-any.whl` (SHA-256
`5a08f47025d7d2502ca1434017098ba9ad26ab253cbfde8065aa4accc0d22afb`), unpacked into
`Resources/python/lib/python3.13/site-packages`. MIT License, Copyright (c) 2016 Dan Ryan
and the pip contributors. Its vendored libraries (requests, urllib3, rich, packaging,
pygments, truststore, …) keep their own licences, copied along in
`pip-26.3.1.dist-info/licenses/`.
