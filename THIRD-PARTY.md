# Third-party parts

This repository contains changes to, and small parts of, the projects below. The build scripts download the rest from the original sources. The model files are not part of this repository and have their own terms, see the pages linked in [docs/1-SOFTWARE.md](docs/1-SOFTWARE.md).

| Part | Based on | Licence |
|---|---|---|
| `patches/strata-0.2.32-mi50.patch` | [Strata](https://github.com/Niko1221/Strata) 0.2.32, with work from [freapsy/strata-mi50](https://github.com/freapsy/strata-mi50). Strata's split engine derives from [sFNX](https://github.com/johnfink8/sfnx). | MIT |
| `config/compare/strata-0.2.32.json` (only for our comparison) | the MI50 port in [ML-gfx906](https://github.com/mixa3607/ML-gfx906), PR 38 | MIT |
| `patches/strata-0.2.40-gfx906-layout.patch` | [Strata](https://github.com/Niko1221/Strata) 0.2.40, one changed line | MIT |
| `patches/vision-main.patch` | [strata-gfx906](https://github.com/pfandl/strata-gfx906) | MIT |
| `patches/vision-clip.patch` | [llama.cpp](https://github.com/ggml-org/llama.cpp) | MIT |
| `data/draft_vocab_de_en.bin` | the English word list of Strata, extended by us | MIT |
| `data/images/B02.jpg`, `B04.jpg` | pictures by Philip Halling and Derek Harper from geograph.org.uk via Wikimedia Commons, scaled by us, see [`data/images/CREDITS.md`](data/images/CREDITS.md) | CC BY-SA 2.0 |
| `data/images/B01.jpg`, `B03.jpg` | public domain pictures from Wikimedia Commons, see the same file | public domain |
| `patches/kernel-0458.patch`, the two-line kernel change, also shown in [`docs/3-KERNEL-P2P.md`](docs/3-KERNEL-P2P.md) (`drivers/pci/p2pdma.c`) | the Linux kernel. The other kernel change is not in this repository: the guide downloads it from the Linux source. | GPL-2.0, like the file it changes, see [`LICENSES/GPL-2.0.txt`](LICENSES/GPL-2.0.txt) |

## Strata, strata-mi50 and strata-gfx906

```
MIT License

Copyright (c) 2026 Niko1221 and the Strata contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## llama.cpp

```
MIT License

Copyright (c) 2023-2026 The ggml authors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## sFNX

```
MIT License

Copyright (c) 2026 John Fink

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## ML-gfx906

```
The MIT License (MIT)

Copyright (c) <year> Adam Veldhousen

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```
