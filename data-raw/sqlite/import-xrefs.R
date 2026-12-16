###############################################################################
## Import miRBase's links to external databases into the table `mi_xref`.
##
## Run from the repository root:
##   Rscript data-raw/sqlite/import-xrefs.R
##
## Source: id_mapping.tsv of the latest miRBase release (XREF_RELEASE). It has
## four tab-separated columns and no header: hairpin accession, hairpin name,
## database, external ID. Keys are precursors (MI) only; matures reach their
## links through mi2mimat.
##
## The table holds the links of one release only. Every run replaces all rows,
## so it is re-runnable, and for a new release only XREF_RELEASE changes.
## Rows of hairpins retired before XREF_RELEASE are kept as published: they are
## joined by accession, never by the name in the file (some old names now
## belong to other hairpins).
##
## Download, HTML check and checksum pinning are shared with import-23.R.
###############################################################################

source(file.path("data-raw", "sqlite", "import-23.R"))

XREF_RELEASE = "23.1"
XREF_FILE    = "id_mapping.tsv"

## Labels as miRBase publishes them -> labels stored. An unknown label stops
## the import, so adding a database is a conscious decision.
XREF_LABELS = c(EntrezGene = "EntrezGene", HGNC = "HGNC", MGI = "MGI",
                MirGeneDB = "MirGeneDB", reactome = "Reactome",
                RNAcentral = "RNAcentral", Rfam = "Rfam")

readXrefs = function(path) {
    lines = readLines(path, warn = FALSE)
    lines = lines[nzchar(lines)]
    fields = strsplit(lines, "\t", fixed = TRUE)
    n = lengths(fields)
    ## strsplit drops a trailing empty field, so also check the line itself.
    bad = which(n != 4L | grepl("\t$", lines))
    if (length(bad))
        stop(length(bad), " line(s) without exactly 4 fields, first: line ", bad[1])
    m = do.call(rbind, fields)
    data.frame(accession_mi = m[, 1], name = m[, 2], database = m[, 3],
               xref = m[, 4], stringsAsFactors = FALSE)
}

validateXrefs = function(con, x) {
    problems = character()
    if (any(!nzchar(as.matrix(x)))) problems = c(problems, "empty fields")
    if (any(!grepl("^MI[0-9]{7}$", x$accession_mi)))
        problems = c(problems, "accessions not of the form MI0000000")
    unknown = setdiff(unique(x$database), names(XREF_LABELS))
    if (length(unknown))
        problems = c(problems, paste("unknown database label(s):",
                                     paste(unknown, collapse = ", ")))

    known = dbGetQuery(con, "SELECT DISTINCT accession FROM mi")$accession
    missing = setdiff(unique(x$accession_mi), known)
    if (length(missing))
        problems = c(problems, sprintf("%d accession(s) not in any release of mi, e.g. %s",
                                       length(missing), missing[1]))

    current = dbGetQuery(con, sprintf(
        "SELECT accession, name FROM mi WHERE version = %s", XREF_RELEASE))
    if (nrow(current) == 0)
        problems = c(problems, paste("release", XREF_RELEASE, "is not in mi"))
    inRel = x[x$accession_mi %in% current$accession, ]
    expected = current$name[match(inRel$accession_mi, current$accession)]
    wrong = inRel$name != expected
    if (any(wrong))
        problems = c(problems, sprintf("%d row(s) whose name differs from mi %s, e.g. %s",
                                       sum(wrong), XREF_RELEASE, inRel$accession_mi[wrong][1]))

    if (length(problems))
        stop("id_mapping.tsv failed validation:\n  - ",
             paste(problems, collapse = "\n  - "))
    message(sprintf("Validated %d rows: %d accessions, %d of them not in %s.",
                    nrow(x), length(unique(x$accession_mi)),
                    length(setdiff(unique(x$accession_mi), current$accession)),
                    XREF_RELEASE))
}

importXrefs = function(con, x) {
    rows = unique(data.frame(accession_mi = x$accession_mi,
                             database = unname(XREF_LABELS[x$database]),
                             xref = x$xref,
                             version = as.numeric(XREF_RELEASE),
                             stringsAsFactors = FALSE))
    dbWithTransaction(con, {
        dbExecute(con, paste("CREATE TABLE IF NOT EXISTS mi_xref",
                             "(accession_mi TEXT, database TEXT, xref TEXT, version REAL)"))
        dbExecute(con, "DELETE FROM mi_xref")
        dbAppendTable(con, "mi_xref", rows)
    })
    message(sprintf("Inserted %d rows (%d duplicate(s) dropped).",
                    nrow(rows), nrow(x) - nrow(rows)))
    print(dbGetQuery(con, paste("SELECT database, COUNT(*) AS n FROM mi_xref",
                                "GROUP BY database ORDER BY n DESC")),
          row.names = FALSE)
}

mainXrefs = function() {
    if (!file.exists(DB_PATH)) stop("Run from the repository root (", DB_PATH, " not found).")
    path = fetch(sprintf("%s/%s/%s", BASE_URL, XREF_RELEASE, XREF_FILE),
                 XREF_RELEASE, XREF_FILE)
    x = readXrefs(path)
    con = dbConnect(SQLite(), DB_PATH)
    on.exit(dbDisconnect(con), add = TRUE)
    validateXrefs(con, x)
    importXrefs(con, x)
    message(sprintf("\nDone. %s is now %.1f MB.", DB_PATH, file.size(DB_PATH) / 2^20))
}

if (sys.nframe() == 0L) mainXrefs()
