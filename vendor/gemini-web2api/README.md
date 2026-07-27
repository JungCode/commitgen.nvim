Vendored from https://github.com/Sophomoresty/gemini-web2api (MIT, see `LICENSE`
in this directory), commit as of 2026-07-27.

commitgen.nvim bundles this file so `:CommitGen` can auto-start the local
proxy server on demand — no separate clone/install step for the user. Not
modified from upstream. To pick up upstream fixes, replace
`gemini_web2api.py` with the latest version from the source repo.

Requires Python 3.8+ and `pip install httpx` (only needed for streaming;
commitgen.nvim uses non-streaming requests so plain `python3` may work
without it, but installing `httpx` is recommended for reliability).
