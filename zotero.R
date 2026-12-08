# Write the data behind Works and Reading from my Zotero library
#
# Each listing reads a YAML file in bibliography/ made from Zotero:
#   My Publications -> works.yml (works.qmd, homepage)
#   "Reviews" -> reviews.yml  (works.qmd)
#   "Reading" -> reading.yml  (reading.qmd, homepage)
#
# Run from the project root with `make data`; `make publish` runs it first.
# Needs Zotero running with Better BibTeX. If Zotero isn't running, the
# current YAML files are kept.

library(tidyverse)
library(httr2)
library(yaml)

zotero <- Sys.getenv("ZOTERO_URL", "http://127.0.0.1:23119")

# Zotero -------------------------------------------------------------------

zotero_running <- function() {
  ping <- request(str_c(zotero, "/connector/ping"))
  tryCatch(resp_status(req_perform(ping)) == 200, error = \(e) FALSE)
}

# All items in a collection (or, with no name, the whole library), with their
# notes, as one Better BibTeX export
read_collection <- function(name = NULL) {
  path <- if (is.null(name)) "" else str_c("/collection/", name)
  str_glue("{zotero}/better-bibtex/export?/library;name:My%20Library{path}.jzon") |>
    request() |>
    req_perform() |>
    resp_body_json(check_type = FALSE) |> # Better BibTeX says text/plain
    pluck("items") |>
    map(\(item) discard(item, \(x) identical(x, ""))) # Drop empty fields
}

# Fields both pages use
common_fields <- function(item) {
  list(
    title = item$title,
    url = if (!is.null(item$DOI)) {
      str_c("https://doi.org/", str_remove(item$DOI, "^https?://(dx\\.)?doi\\.org/"))
    } else {
      item$url
    },
    authors = format_authors(item$creators),
    source = item$publicationTitle %||% item$repository %||% item$publisher %||%
      item$place %||% item$websiteTitle %||% item$blogTitle
  )
}

# "Vuorre", "Vuorre & Kay", "Vuorre, Kay & Bolger"
format_authors <- function(creators) {
  if (length(creators) == 0) return(NULL)
  map_chr(creators, \(x) x$lastName %||% x$name) |>
    knitr::combine_words(and = " & ", oxford_comma = FALSE) |>
    as.character()
}

# Leave out missing fields so they don't appear in the YAML
drop_empty <- function(x) discard(x, \(v) length(v) == 0 || anyNA(v))

# Zotero's Extra field, written as "key: value" lines
read_extra <- function(extra) {
  x <- tryCatch(yaml.load(extra %||% ""), error = \(e) NULL)
  if (is.list(x)) x else list()
}

if (!zotero_running()) {
  message("Zotero isn't running; keeping the current Works, Reading and Reviews data.")
  quit(save = "no")
}

# Works --------------------------------------------------------------------

# Copy an item's PDF to bibliography/files/ (git-ignored; published with the
# site) and return its path there
copy_pdf <- function(item) {
  paths <- map_chr(item$attachments %||% list(), \(x) x$path %||% "")
  from <- paths[str_ends(paths, ".pdf")][1]
  if (is.na(from)) return(NULL)
  to <- file.path("bibliography/files", basename(dirname(from)), basename(from))
  if (file.exists(from)) {
    dir.create(dirname(to), recursive = TRUE, showWarnings = FALSE)
    file.copy(from, to, overwrite = TRUE)
  }
  to
}

works_entry <- function(item) {
  extra <- read_extra(item$extra)
  c(
    common_fields(item),
    list(
      date = item$date,
      type = item$itemType,
      meeting = item$meetingName,
      file = copy_pdf(item),
      code = extra$code,
      data = extra$data,
      categories = str_to_lower(map_chr(item$tags, "tag")),
      abstract = item$abstractNote
    )
  ) |>
    drop_empty()
}

# Lowercased DOI in a DOI or link, else NA
find_doi <- function(x) str_to_lower(str_extract(x %||% "", "10\\.\\d{4,9}/\\S+"))

# A preprint's Extra names the article it became ("publication: <DOI>"), so
# both get the article's DOI. Every other item is a work of its own.
work_id <- function(item) {
  coalesce(
    find_doi(read_extra(item$extra)$publication),
    find_doi(item$DOI %||% item$url),
    item$itemKey
  )
}

# One entry for a paper's versions, preprints first: "PsyArXiv (pdf) ·
# Journal (pdf)". The last version (the article, once published) gives the
# title, link and authors; the date is the newest version's.
merge_versions <- function(versions) {
  dates <- map_chr(versions, \(x) x$date %||% "")
  versions <- versions[order(map_chr(versions, "type") != "preprint", dates)]
  last_with <- \(key) pluck(compact(map(rev(versions), key)), 1)
  modifyList(
    versions[[length(versions)]],
    list(
      date = na_if(max(dates), ""),
      versions = map(versions, \(x) drop_empty(x[c("source", "url", "file")])),
      source = NULL,
      file = NULL,
      code = last_with("code"),
      data = last_with("data"),
      abstract = last_with("abstract"),
      categories = unique(unlist(map(versions, "categories")))
    )
  ) |>
    drop_empty()
}

papers <- c("journalArticle", "preprint", "book")
works_types <- c(papers, "presentation", "computerProgram")

# Items in My Publications
cv <- read_collection() |>
  keep(\(item) isTRUE(item$inPublications) && item$itemType %in% works_types)
ids <- map_chr(cv, work_id)
entries <- map(cv, works_entry)

unique(ids) |>
  map(\(id) {
    work <- entries[ids == id]
    if (work[[1]]$type %in% papers) merge_versions(work) else work[[1]]
  }) |>
  write_yaml("bibliography/works.yml")

# Reading ------------------------------------------------------------------

# The newest note whose first line is "Comment", as HTML without that word.
# Other notes stay private.
find_comment <- function(notes) {
  is_comment <- \(x) str_detect(x$note, regex("^(\\s|<[^>]+>)*comment\\b", ignore_case = TRUE))
  notes <- keep(notes, is_comment)
  if (length(notes) == 0) return(NULL)
  newest <- notes[[which.max(ymd_hms(map_chr(notes, "dateAdded")))]]
  list(
    html = newest$note |>
      str_remove(regex("comment\\b:?", ignore_case = TRUE)) |>
      str_remove_all("<(p|h[1-6])>\\s*</\\1>"), # The emptied first line
    added = newest$dateAdded
  )
}

reading_entry <- function(item) {
  extra <- read_extra(item$extra)
  comment <- find_comment(item$notes)
  # When I read it: "read: 2026-11-03" in Extra, else when I wrote the
  # comment, else when I added the item to Zotero
  added <- comment$added %||% item$dateAdded
  c(
    common_fields(item),
    list(
      date = extra$read %||% as.character(as_date(ymd_hms(added), tz = "Europe/Amsterdam")),
      year = str_extract(item$date %||% "", "\\d{4}"),
      comment = comment$html
    )
  ) |>
    drop_empty()
}

read_collection("Reading") |>
  map(reading_entry) |>
  write_yaml("bibliography/reading.yml")

# Reviews ------------------------------------------------------------------

# Pages saved with the Zotero browser button from PREreview and PCI. A PCI
# page is a recommendation; when I'm not its author, it holds my review.
review_entry <- function(item) {
  url <- item$url %||% ""
  venue <- case_when(
    str_detect(url, "rr\\.peercommunityin") ~ "PCI Registered Reports",
    str_detect(url, "psych\\.peercommunityin") ~ "PCI Psych",
    str_detect(url, "prereview\\.org") ~ "PREreview",
    .default = item$publicationTitle %||% item$websiteTitle %||% ""
  )
  mine <- "Vuorre" %in% map_chr(item$creators, \(x) x$lastName %||% x$name)
  role <- if (str_detect(venue, "^PCI") && mine) "Recommendation" else "Review"
  # PREreview titles arrive as "PREreview of <title> | PREreview", wrapped in
  # invisible direction marks
  title <- item$title |>
    str_remove_all("[\u200e\u200f\u2066-\u2069]") |>
    str_remove(" \\| PREreview$") |>
    str_remove("^(Structured )?PREreview of ") |>
    (\(x) str_c(str_to_upper(str_sub(x, 1, 1)), str_sub(x, 2)))()
  common_fields(item) |>
    modifyList(list(title = title, source = str_c(role, ", ", venue), date = item$date)) |>
    drop_empty()
}

read_collection("Reviews") |>
  map(review_entry) |>
  write_yaml("bibliography/reviews.yml")
