###############################################################################
## Import miRBase releases 23 and 23.1 into the shipped SQLite database.
##
## Run from the repository root:
##   Rscript data-raw/sqlite/import-23.R validate   # release-22 checks only
##   Rscript data-raw/sqlite/import-23.R            # validate, then import
##
## The historical build (populating.R) parsed per-release miRBase .xls files,
## which miRBase no longer distributes. From release 23 the inputs are:
##   mature.fa  -> mimat      (name, MIMAT accession, sequence)
##   hairpin.fa -> mi         (name, MI accession, sequence)
##   <org>.gff3 -> mi2mimat   (exact Derives_from links; 31 species)
## miRNA.dat (all-species links) and organisms.txt are not downloadable for
## 23/23.1, so for species without a GFF3 file the mature-to-precursor links
## are derived (see deriveLinks) and flagged with mi2mimat.source = 'derived'.
##
## Before touching the database the parser is validated on release 22: it must
## reproduce the shipped v22 rows of `mimat` and `mi` (including mi.change)
## exactly, and the derived links must reproduce v22 `mi2mimat` with at most
## one missed link. The import aborts if any check fails.
##
## Raw files are downloaded to data-raw/miRBase/release-files/ (ignored by git
## and by R CMD build). Their SHA-256 checksums are pinned in
## data-raw/miRBase/release-files.sha256: entries are added on first download
## and verified on every later run.
###############################################################################

suppressPackageStartupMessages({
    library(DBI)
    library(RSQLite)
})

DB_PATH       = file.path("inst", "extdata", "miRBaseVersions.sqlite")
CACHE_DIR     = file.path("data-raw", "miRBase", "release-files")
MANIFEST      = file.path("data-raw", "miRBase", "release-files.sha256")
BASE_URL      = "https://www.mirbase.org/download_version_files"
GFF_BASE_URL  = "https://www.mirbase.org/download_version_genome_files"
NEW_RELEASES  = c("23", "23.1")
SOURCE_DATE   = "16-Sep-2026"   # ##date of the 23.1 GFF3 files
SOURCE_URL    = "https://www.mirbase.org/download/"
## Species with genome coordinates (GFF3) in releases 23 and 23.1.
GFF_SPECIES   = c("aae", "ame", "ath", "bmo", "bta", "cbr", "cel", "cfa",
                  "cre", "dme", "dps", "dre", "ebv", "fru", "gga", "hcmv",
                  "hsa", "kshv", "mdo", "mghv", "mml", "mmu", "osa", "ptc",
                  "ptr", "rno", "sme", "tni", "vvi", "xtr", "zma")

options(HTTPUserAgent = "miRBaseVersions.db data-raw import (R)")

## ---------------------------------------------------------------------------
## Downloads with pinned checksums
## ---------------------------------------------------------------------------

sha256 = function(path) {
    if (exists("sha256sum", envir = asNamespace("tools"))) {
        unname(tools::sha256sum(path))
    } else {
        digest::digest(file = path, algo = "sha256")
    }
}

readManifest = function() {
    if (!file.exists(MANIFEST)) return(setNames(character(), character()))
    m = read.table(MANIFEST, col.names = c("hash", "file"),
                   colClasses = "character")
    setNames(m$hash, m$file)
}

fetch = function(url, rel, file) {
    dest = file.path(CACHE_DIR, rel, file)
    if (!file.exists(dest)) {
        dir.create(dirname(dest), recursive = TRUE, showWarnings = FALSE)
        message("Downloading ", url)
        status = download.file(url, dest, mode = "wb", quiet = TRUE,
                               method = "libcurl")
        if (status != 0) stop("Download failed: ", url)
        head = readLines(dest, n = 3, warn = FALSE)
        if (any(grepl("<html|<!doctype", head, ignore.case = TRUE))) {
            unlink(dest)
            stop("Server returned an HTML page instead of data: ", url)
        }
    }
    key = file.path(rel, file)
    hash = sha256(dest)
    pinned = readManifest()
    if (key %in% names(pinned)) {
        if (pinned[[key]] != hash)
            stop("Checksum mismatch for ", key, ": the file changed upstream ",
                 "or the download is corrupt. Delete it and re-run, or ",
                 "review and update ", MANIFEST, ".")
    } else {
        cat(hash, "  ", key, "\n", sep = "", file = MANIFEST, append = TRUE)
        message("Pinned new checksum for ", key)
    }
    dest
}

fetchRelease = function(rel, gff = FALSE) {
    files = list(
        mature  = fetch(sprintf("%s/%s/mature.fa", BASE_URL, rel), rel, "mature.fa"),
        hairpin = fetch(sprintf("%s/%s/hairpin.fa", BASE_URL, rel), rel, "hairpin.fa"))
    if (gff) {
        files$gff = vapply(GFF_SPECIES, function(org) {
            fetch(sprintf("%s/%s/%s.gff3", GFF_BASE_URL, rel, org),
                  rel, file.path("genomes", paste0(org, ".gff3")))
        }, character(1))
    }
    files
}

## ---------------------------------------------------------------------------
## Parsing
## ---------------------------------------------------------------------------

## Returns one row per FASTA record: name, accession, species, sequence,
## organism (the miRBase species code, i.e. the name prefix).
readMirbaseFasta = function(path, type = c("mature", "hairpin")) {
    type = match.arg(type)
    lines = readLines(path, warn = FALSE)
    isHead = startsWith(lines, ">")
    group = cumsum(isHead)
    seqs = vapply(split(lines[!isHead], group[!isHead]), paste, character(1),
                  collapse = "")
    header = substring(lines[isHead], 2)
    ## Header: name accession <species words...> <id> [stem-loop | stem loop]
    if (type == "hairpin") {
        stopifnot(all(grepl(" stem[- ]loop$", header)))
        header = sub(" stem[- ]loop$", "", header)
    }
    fields = strsplit(header, " ", fixed = TRUE)
    nTrail = 1L
    df = data.frame(
        name      = vapply(fields, `[`, character(1), 1),
        accession = vapply(fields, `[`, character(1), 2),
        species   = vapply(fields, function(f) {
            paste(f[3:(length(f) - nTrail)], collapse = " ")
        }, character(1)),
        sequence  = unname(seqs[as.character(seq_along(fields))]),
        stringsAsFactors = FALSE)
    df$organism = sub("-.*$", "", df$name)
    stopifnot(!anyNA(df$sequence), !anyDuplicated(df$accession))
    df
}

## mi.change relative to the previous release, using the existing labels.
computeChange = function(cur, prev) {
    i = match(cur$accession, prev$accession)
    nameChanged = !is.na(i) & cur$name != prev$name[i]
    seqChanged  = !is.na(i) & cur$sequence != prev$sequence[i]
    ifelse(is.na(i), "NEW",
    ifelse(nameChanged & seqChanged, "SEQUENCE/NAME",
    ifelse(nameChanged, "NAME",
    ifelse(seqChanged, "SEQUENCE", "UNCHANGED"))))
}

## Exact mature -> precursor links from miRBase GFF3 files (Derives_from).
readGffLinks = function(paths) {
    do.call(rbind, lapply(paths, function(path) {
        lines = readLines(path, warn = FALSE)
        lines = lines[!startsWith(lines, "#") & nzchar(lines)]
        cols = strsplit(lines, "\t", fixed = TRUE)
        type = vapply(cols, `[`, character(1), 3)
        attr = lapply(cols, function(x) {
            kv = strsplit(strsplit(x[9], ";", fixed = TRUE)[[1]], "=", fixed = TRUE)
            setNames(vapply(kv, `[`, character(1), 2),
                     vapply(kv, `[`, character(1), 1))
        })
        prim = type == "miRNA_primary_transcript"
        ## Transcript IDs can carry a copy suffix (MI0000060_1); Alias is the
        ## plain MI accession.
        miById = setNames(vapply(attr[prim], `[[`, character(1), "Alias"),
                          vapply(attr[prim], `[[`, character(1), "ID"))
        mat = attr[type == "miRNA"]
        if (!length(mat)) return(NULL)
        data.frame(
            accession_mi    = unname(miById[vapply(mat, `[[`, character(1), "Derives_from")]),
            accession_mimat = vapply(mat, `[[`, character(1), "Alias"),
            stringsAsFactors = FALSE)
    })) |> unique()
}

## Derived links: a mature links to the hairpins of the same organism that
## contain its sequence. Among those, keep the hairpins whose names fit the
## miRBase naming scheme (mature name minus -5p/-3p/*/.N suffixes equals the
## hairpin name, or the hairpin name minus a trailing paralog index -N). If no
## candidate fits by name, keep all sequence matches.
matureStem  = function(x) sub("((-[35]p)|\\*|\\.[0-9]+)+$", "", tolower(x))
hairpinStem = function(x) sub("-[0-9]+$", "", tolower(x))

deriveLinks = function(mature, hairpin) {
    byOrg = split(hairpin, hairpin$organism)
    out = lapply(seq_len(nrow(mature)), function(k) {
        h = byOrg[[mature$organism[k]]]
        if (is.null(h)) return(NULL)
        hit = grepl(mature$sequence[k], h$sequence, fixed = TRUE)
        if (!any(hit)) return(NULL)
        h = h[hit, , drop = FALSE]
        stem = matureStem(mature$name[k])
        named = tolower(h$name) == stem | hairpinStem(h$name) == stem
        if (any(named)) h = h[named, , drop = FALSE]
        data.frame(accession_mi = h$accession,
                   accession_mimat = mature$accession[k],
                   stringsAsFactors = FALSE)
    })
    unique(do.call(rbind, out))
}

## GFF3 links for the species that have them; derived links for every other
## mature (including GFF3-species matures that have no Derives_from entry).
buildLinks = function(mature, hairpin, gffPaths) {
    gff = readGffLinks(gffPaths)
    gff = gff[gff$accession_mimat %in% mature$accession &
              gff$accession_mi %in% hairpin$accession, ]
    gff$source = "gff3"
    rest = mature[!(mature$accession %in% gff$accession_mimat), ]
    derived = deriveLinks(rest, hairpin)
    derived$source = rep("derived", nrow(derived))
    rbind(gff, derived)
}

## ---------------------------------------------------------------------------
## Validation on release 22
## ---------------------------------------------------------------------------

key = function(df, cols) do.call(paste, c(df[cols], sep = "\r"))

validateRelease22 = function(con) {
    message("\n== Validating the parser on release 22 ==")
    f = fetchRelease("22")
    mat = readMirbaseFasta(f$mature, "mature")
    hp  = readMirbaseFasta(f$hairpin, "hairpin")
    ok = TRUE
    report = function(label, pass, detail) {
        message(sprintf("  [%s] %s: %s", if (pass) "PASS" else "FAIL", label, detail))
        ok <<- ok && pass
    }

    db = dbGetQuery(con, "SELECT accession, name, sequence, organism FROM mimat WHERE version = 22")
    cols = c("accession", "name", "sequence", "organism")
    a = key(mat, cols); b = key(db, cols)
    report("mimat v22", setequal(a, b) && length(a) == length(b),
           sprintf("parsed %d, shipped %d, only parsed %d, only shipped %d",
                   length(a), length(b), length(setdiff(a, b)), length(setdiff(b, a))))

    db = dbGetQuery(con, "SELECT accession, name, sequence, organism, change FROM mi WHERE version = 22")
    prev = dbGetQuery(con, "SELECT accession, name, sequence FROM mi WHERE version = 21")
    hp$change = computeChange(hp, prev)
    cols = c("accession", "name", "sequence", "organism", "change")
    a = key(hp, cols); b = key(db, cols)
    report("mi v22 incl. change", setequal(a, b) && length(a) == length(b),
           sprintf("parsed %d, shipped %d, only parsed %d, only shipped %d",
                   length(a), length(b), length(setdiff(a, b)), length(setdiff(b, a))))

    truth = dbGetQuery(con, "SELECT accession_mi, accession_mimat FROM mi2mimat WHERE version = 22")
    links = deriveLinks(mat, hp)
    cols = c("accession_mi", "accession_mimat")
    a = key(links, cols); b = key(unique(truth), cols)
    missed = length(setdiff(b, a)); extra = length(setdiff(a, b))
    report("derived links vs mi2mimat v22", missed <= 1,
           sprintf("%d real links, missed %d, extra %d (%.1f%%)",
                   length(b), missed, extra, 100 * extra / length(a)))
    if (!ok) stop("Release-22 validation failed; the database was not changed.")
    message("  All release-22 checks passed.")
}

## ---------------------------------------------------------------------------
## Import
## ---------------------------------------------------------------------------

importReleases = function(con) {
    message("\n== Importing releases ", paste(NEW_RELEASES, collapse = ", "), " ==")
    nums = as.numeric(NEW_RELEASES)
    numList = paste(sprintf("%.1f", nums), collapse = ", ")

    ## Precursor sequences are stored once (mi_sequence + mi_entry, view mi).
    source(file.path("data-raw", "sqlite", "mi-sequences.R"))
    migrateMiSequences(con)

    dbWithTransaction(con, {
        ## Re-runnable: drop anything a previous run inserted.
        for (t in c("mimat", "mi2mimat"))
            dbExecute(con, sprintf("DELETE FROM %s WHERE version IN (%s)", t, numList))
        deleteMiVersions(con, numList)
        dbExecute(con, sprintf("DELETE FROM version WHERE number IN (%s)", numList))

        if (!("source" %in% dbListFields(con, "mi2mimat")))
            dbExecute(con, "ALTER TABLE mi2mimat ADD COLUMN source TEXT")
        dbExecute(con, "UPDATE mi2mimat SET source = 'miRBase' WHERE source IS NULL")

        prevMi = dbGetQuery(con, "SELECT accession, name, sequence FROM mi WHERE version = 22")
        species = data.frame(organism = character(), name = character())
        for (k in seq_along(NEW_RELEASES)) {
            rel = NEW_RELEASES[k]; ver = nums[k]
            f = fetchRelease(rel, gff = TRUE)
            mat = readMirbaseFasta(f$mature, "mature")
            hp  = readMirbaseFasta(f$hairpin, "hairpin")
            hp$change = computeChange(hp, prevMi)
            links = buildLinks(mat, hp, f$gff)

            dbAppendTable(con, "mimat", data.frame(
                accession = mat$accession, name = mat$name, sequence = mat$sequence,
                version = ver, organism = mat$organism))
            appendMi(con, data.frame(
                accession = hp$accession, name = hp$name, change = hp$change,
                sequence = hp$sequence, version = ver, organism = hp$organism))
            dbAppendTable(con, "mi2mimat", data.frame(
                accession_mi = links$accession_mi, accession_mimat = links$accession_mimat,
                version = ver, source = links$source))
            dbAppendTable(con, "version", data.frame(number = ver, information = NA_integer_))

            species = unique(rbind(species,
                setNames(unique(rbind(mat[c("organism", "species")], hp[c("organism", "species")])),
                         c("organism", "name"))))
            unlinked = sum(!(mat$accession %in% links$accession_mimat))
            message(sprintf("  %s: mimat %d, mi %d, mi2mimat %d (gff3 %d, derived %d), matures without a link %d",
                            rel, nrow(mat), nrow(hp), nrow(links), sum(links$source == "gff3"),
                            sum(links$source == "derived"), unlinked))
            prevMi = hp[c("accession", "name", "sequence")]
        }

        ## Species new since release 22: name from the FASTA headers; tree and
        ## NCBI taxid stay NA until miRBase serves organisms.txt again.
        known = dbGetQuery(con, "SELECT organism FROM organism")$organism
        new = species[!(species$organism %in% known) & !duplicated(species$organism), ]
        if (nrow(new)) {
            df = data.frame(organism = new$organism, division = toupper(new$organism),
                            name = new$name, tree = NA_character_, NCBI.taxid = NA_integer_,
                            check.names = FALSE)
            dbAppendTable(con, "organism", df)
        }
        message(sprintf("  organism: %d new species added", nrow(new)))

        dbExecute(con, "UPDATE metadata SET value = ? WHERE name = 'MBNSOURCEDATE'",
                  params = list(SOURCE_DATE))
        dbExecute(con, "UPDATE metadata SET value = ? WHERE name = 'MBNSOURCEURL'",
                  params = list(SOURCE_URL))
    })
}

## ---------------------------------------------------------------------------
## Main
## ---------------------------------------------------------------------------

main = function(args) {
    if (!file.exists(DB_PATH)) stop("Run from the repository root (", DB_PATH, " not found).")
    con = dbConnect(SQLite(), DB_PATH)
    on.exit(if (dbIsValid(con)) dbDisconnect(con), add = TRUE)

    validateRelease22(con)
    if (identical(args, "validate")) return(invisible())

    importReleases(con)
    dbDisconnect(con)

    message("\n== Creating views and current_version ==")
    source(file.path("data-raw", "sqlite", "creating-views.R"))

    con = dbConnect(SQLite(), DB_PATH)
    dbExecute(con, "VACUUM")
    dbDisconnect(con)
    message(sprintf("\nDone. %s is now %.1f MB.", DB_PATH, file.size(DB_PATH) / 2^20))
}

if (sys.nframe() == 0L) main(commandArgs(trailingOnly = TRUE))
