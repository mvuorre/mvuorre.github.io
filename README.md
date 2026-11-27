## Matti's homepage

This repository contains the source of my website <https://vuorre.com>. Created with Quarto.

## Requirements

- Quarto

## Render / Publish

```bash
make data # Refreshes Zotero pulls
quarto preview # Local preview
make publish # Render everything and publish to gh-pages
```

## Reproducibility

None. When writing a post with computations, set working directory to that file's path. This ensures `quarto render` and interactive have the same working dir when running code.
