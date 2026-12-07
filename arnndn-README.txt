Model files for the ffmpeg filter arnndn (RNNoise speech denoiser)
===================================================================

Source: https://github.com/richardpl/arnndn-models (branch master, 2020-12-04)

File       Model                   Expected signal          Expected noise   Typical use
bd.rnnn    beguiling-drafter       voice (with laughter)    recording        interviews, podcasts, conversations
cb.rnnn    conjoined-burgers       general                  recording        general-purpose noise reduction
lq.rnnn    leavened-quisling       voice                    general          voice recordings with varied background noise
mp.rnnn    marathon-prescription   general                  general          mixed audio environments
sh.rnnn    somnolent-hogwash       speech                   recording        speech-focused recordings
std.rnnn   original RNNoise model  speech                   general          general speech denoising

"Voice" differs from "speech" by non-speech human sounds such as laughter.

Licences
--------

bd, cb, lq, mp, sh: trained by Gregor Richards for rnnoise-nu,
https://github.com/GregorR/rnnoise-models. Its README states that, apart from
the tools/ directory, none of that work is creative and thus none of it is
subject to copyright.

std: the model bundled with Xiph RNNoise, https://github.com/xiph/rnnoise,
under the following licence (BSD-3-Clause):

Copyright (c) 2007-2017, 2024 Jean-Marc Valin
Copyright (c) 2023 Amazon
Copyright (c) 2017, Mozilla
Copyright (c) 2005-2017, Xiph.Org Foundation
Copyright (c) 2003-2004, Mark Borgerding

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:

- Redistributions of source code must retain the above copyright
notice, this list of conditions and the following disclaimer.

- Redistributions in binary form must reproduce the above copyright
notice, this list of conditions and the following disclaimer in the
documentation and/or other materials provided with the distribution.

- Neither the name of the Xiph.Org Foundation nor the names of its
contributors may be used to endorse or promote products derived from
this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
``AS IS'' AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL THE FOUNDATION
OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
