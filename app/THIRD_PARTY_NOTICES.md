# Preview palettes

`rust/crates/mobir3-ffi/src/palettes.rgba` is generated from the Inferno, Hot,
Jet, and Turbo lookup tables in [OpenCV 5.1.0 `colormap.cpp`](https://github.com/opencv/opencv/blob/5.1.0/modules/imgproc/src/colormap.cpp).
The OpenCV distribution is licensed under [Apache-2.0](LICENSE.Apache-2.0).
The source file also carries this notice:

> Copyright (c) 2011. Philipp Wagner &lt;bytefish[at]gmx[dot]de&gt;.
> Released to public domain under terms of the BSD Simplified license.
>
> Redistribution and use in source and binary forms, with or without
> modification, are permitted provided that the following conditions are met:
>
> - Redistributions of source code must retain the above copyright notice,
>   this list of conditions and the following disclaimer.
> - Redistributions in binary form must reproduce the above copyright notice,
>   this list of conditions and the following disclaimer in the documentation
>   and/or other materials provided with the distribution.
> - Neither the name of the organization nor the names of its contributors may
>   be used to endorse or promote products derived from this software without
>   specific prior written permission.
>
> See &lt;http://www.opensource.org/licenses/bsd-license&gt;

The [BSD 3-Clause disclaimer](https://opensource.org/license/bsd-3-clause) is:

> THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
> AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
> IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
> ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE
> LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
> CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
> SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
> INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
> CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
> ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
> POSSIBILITY OF SUCH DAMAGE.

## Upstream colormaps

- [Turbo](https://gist.github.com/mikhailov-work/ee72ba4191942acecc03fe6da94fc73f):
  Copyright 2019 Google LLC. Licensed under Apache-2.0.
- [Inferno](https://github.com/BIDS/colormap/blob/master/colormaps.py): by Nathaniel
  J. Smith and Stefan van der Walt, released under the
  [CC0 public domain dedication](https://creativecommons.org/publicdomain/zero/1.0/).
