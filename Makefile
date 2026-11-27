publish: data
	quarto publish gh-pages --no-prompt

# Refresh Zotero pulls (needs Zotero with Better BibTeX)
data:
	Rscript zotero.R

.PHONY: publish data
