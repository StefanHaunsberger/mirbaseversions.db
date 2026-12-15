## Precursor (hairpin) sequences stored once.
##
## Most hairpins are unchanged between releases, so a plain `mi` table repeats
## each sequence in every release (miRBase 6.0-23.1: 347,072 rows, 45,117
## distinct sequences). That pushed miRBaseVersions.sqlite over GitHub's
## 100 MiB file limit. The data now lives in two tables:
##
##   mi_sequence (sequence_id INTEGER PRIMARY KEY, sequence TEXT)
##   mi_entry    (accession, name, change, sequence_id, version, organism)
##
## and `mi` is a view with the original columns in the original order
## (accession, name, change, sequence, version, organism). Code that reads
## `mi` (miRNAmeConverter, the tests, import-23.R) is unchanged; code that
## writes precursors uses appendMi().
##
## Run from the repo root to migrate the shipped database (idempotent):
##   Rscript data-raw/sqlite/mi-sequences.R
## import-23.R sources this file and calls migrateMiSequences() itself.

library(DBI)

MI_VIEW_SQL = "CREATE VIEW IF NOT EXISTS mi AS
SELECT e.accession, e.name, e.change, s.sequence, e.version, e.organism
FROM mi_entry e
JOIN mi_sequence s ON s.sequence_id = e.sequence_id"

## TRUE when `mi` is still a plain table (old layout).
miIsTable = function(con) {
    type = dbGetQuery(con, "SELECT type FROM sqlite_master WHERE name = 'mi'")$type
    length(type) == 1 && type == "table"
}

## Convert the old layout into mi_sequence + mi_entry + view `mi`, inside a
## transaction, and check that the view returns exactly the old rows.
migrateMiSequences = function(con) {
    if (!miIsTable(con)) {
        message("mi is already a view over mi_entry/mi_sequence; nothing to do.")
        return(invisible(FALSE))
    }
    ord = "ORDER BY accession, version, name, sequence"
    before = dbGetQuery(con, paste("SELECT * FROM mi", ord))

    dbWithTransaction(con, {
        dbExecute(con, "CREATE TABLE mi_sequence (sequence_id INTEGER PRIMARY KEY, sequence TEXT)")
        dbExecute(con, "INSERT INTO mi_sequence (sequence)
                        SELECT DISTINCT sequence FROM mi ORDER BY sequence")
        dbExecute(con, "CREATE TABLE mi_entry (accession TEXT, name TEXT, change TEXT,
                        sequence_id INTEGER, version REAL, organism TEXT)")
        dbExecute(con, "INSERT INTO mi_entry (accession, name, change, sequence_id, version, organism)
                        SELECT m.accession, m.name, m.change, s.sequence_id, m.version, m.organism
                        FROM mi m JOIN mi_sequence s ON s.sequence = m.sequence")
        dbExecute(con, "DROP TABLE mi")
        dbExecute(con, MI_VIEW_SQL)

        after = dbGetQuery(con, paste("SELECT * FROM mi", ord))
        if (!identical(before, after))
            stop("view mi does not reproduce the old mi table; rolled back")
    })
    message(sprintf("mi migrated: %d rows, %d distinct sequences.",
                    nrow(before),
                    dbGetQuery(con, "SELECT COUNT(*) AS n FROM mi_sequence")$n))
    invisible(TRUE)
}

## Append precursor rows (a data.frame with the columns of view `mi`),
## reusing stored sequences and adding new ones.
appendMi = function(con, df) {
    seqs = unique(df$sequence)
    known = dbGetQuery(con, "SELECT sequence_id, sequence FROM mi_sequence")
    new = setdiff(seqs, known$sequence)
    if (length(new))
        dbAppendTable(con, "mi_sequence", data.frame(sequence = new))
    ids = dbGetQuery(con, "SELECT sequence_id, sequence FROM mi_sequence")
    dbAppendTable(con, "mi_entry", data.frame(
        accession = df$accession, name = df$name, change = df$change,
        sequence_id = ids$sequence_id[match(df$sequence, ids$sequence)],
        version = df$version, organism = df$organism))
}

## Delete the precursor rows of some versions, and sequences no longer used.
deleteMiVersions = function(con, numList) {
    dbExecute(con, sprintf("DELETE FROM mi_entry WHERE version IN (%s)", numList))
    dbExecute(con, "DELETE FROM mi_sequence
                    WHERE sequence_id NOT IN (SELECT sequence_id FROM mi_entry)")
}

if (sys.nframe() == 0L) {
    db = "inst/extdata/miRBaseVersions.sqlite"
    stopifnot(file.exists(db))
    con = dbConnect(RSQLite::SQLite(), db)
    if (migrateMiSequences(con)) {
        dbExecute(con, "VACUUM")
        message(sprintf("%s: %.1f MiB", db, file.size(db) / 2^20))
    }
    dbDisconnect(con)
}
