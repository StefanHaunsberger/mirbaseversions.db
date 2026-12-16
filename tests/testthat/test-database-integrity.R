#
# Database integrity checks
#
# These tests run against the shipped SQLite asset and are intended to
# catch corruption or shape regressions when the database is regenerated
# (e.g. when adding a new miRBase release).
#
# Author: Stefan Haunsberger
###############################################################################

require(miRBaseVersions.db);

context("database integrity");

con = AnnotationDbi::dbconn(miRBaseVersions.db);

test_that("package object is the expected class with a live connection", {

    expect_s4_class(miRBaseVersions.db, "MiRBaseVersionsDb");
    expect_true(DBI::dbIsValid(con));

})

test_that("base tables and metadata are present", {

    tables = DBI::dbListTables(con);
    for (tbl in c("mi", "mimat", "mi2mimat", "version", "organism", "metadata")) {
        expect_true(tbl %in% tables,
                    info = sprintf("missing base table %s", tbl));
    }

})

test_that("mimat has the expected columns and no NULLs", {

    cols = DBI::dbGetQuery(con, "PRAGMA table_info('mimat')")$name;
    expect_equal(cols, c("accession", "name", "sequence", "version", "organism"));

    nulls = DBI::dbGetQuery(con, paste(
        "SELECT count(*) AS n FROM mimat WHERE",
        "accession IS NULL OR name IS NULL OR sequence IS NULL OR",
        "version IS NULL OR organism IS NULL"))$n;
    expect_equal(nulls, 0L);

})

test_that("each VW-MIMAT-* view filters mimat to a single version", {

    views = grep("^vw-mimat-[0-9]+\\.[0-9]$",
                 DBI::dbListTables(con), value = TRUE);
    expect_true(length(views) > 0);

    for (v in views) {
        ## sanity: view has rows
        n = DBI::dbGetQuery(con,
                            sprintf("SELECT count(*) AS n FROM `%s`", v))$n;
        expect_true(n > 0,
                    info = sprintf("view %s is empty", v));

        ## all rows in the view share the same version, and that version
        ## matches the version embedded in the view name
        nv = DBI::dbGetQuery(con,
                             sprintf("SELECT count(DISTINCT version) AS n FROM `%s`", v))$n;
        expect_equal(nv, 1L,
                     info = sprintf("view %s spans more than one version", v));

        viewVersion = sub("^vw-mimat-", "", v);
        rowVersion = DBI::dbGetQuery(con,
                                     sprintf("SELECT DISTINCT version AS v FROM `%s`", v))$v;
        expect_equal(as.numeric(viewVersion), rowVersion,
                     info = sprintf("view %s reports version %s", v, rowVersion));
    }

})

test_that("sum of view row counts equals total mimat row count", {

    ## v22.1 is an alias of v22.0 (miRBase 22.1 only updated the
    ## high-confidence subset, which this package does not model) and
    ## therefore double-counts those rows when summed across views.
    ## Exclude it from the row-conservation check.
    views = grep("^vw-mimat-[0-9]+\\.[0-9]$",
                 DBI::dbListTables(con), value = TRUE);
    views = setdiff(views, "vw-mimat-22.1");

    perView = vapply(views,
                     function(v) DBI::dbGetQuery(con,
                                                 sprintf("SELECT count(*) AS n FROM `%s`", v))$n,
                     integer(1));
    total = DBI::dbGetQuery(con, "SELECT count(*) AS n FROM mimat")$n;

    expect_equal(sum(perView), total);

})

test_that("vw-mimat-22.1 is a row-for-row alias of vw-mimat-22.0", {

    ## miRBase 22.1 only changed the high-confidence subset; sequences,
    ## accessions and names are unchanged from 22.0. The v22.1 view is
    ## defined as a relabelled select over v22.0 rows.
    n22  = DBI::dbGetQuery(con, "SELECT count(*) AS n FROM `vw-mimat-22.0`")$n;
    n221 = DBI::dbGetQuery(con, "SELECT count(*) AS n FROM `vw-mimat-22.1`")$n;
    expect_equal(n221, n22);

    diff_count = DBI::dbGetQuery(con, paste(
        "SELECT count(*) AS n FROM (",
        "  SELECT accession, name, sequence, organism FROM `vw-mimat-22.0`",
        "  EXCEPT",
        "  SELECT accession, name, sequence, organism FROM `vw-mimat-22.1`",
        ")"))$n;
    expect_equal(diff_count, 0L);

})

test_that("version table covers exactly the versions present in mimat (plus alias releases)", {

    vTbl = sort(DBI::dbGetQuery(con, "SELECT number FROM version")$number);
    vMimat = sort(unique(
        DBI::dbGetQuery(con, "SELECT DISTINCT version AS v FROM mimat")$v));

    ## v22.1 is registered in `version` but exists only as an alias view over
    ## v22.0 (no rows in `mimat`). All other entries must align.
    expect_equal(setdiff(vTbl, vMimat), 22.1);
    expect_equal(setdiff(vMimat, vTbl), numeric(0));

})

test_that("organism codes used in mimat overlap the organism dictionary", {

    ## Strict FK is not enforced and a small number of historical organism
    ## codes in mimat are absent from the organism table. Guard against
    ## *full* divergence (e.g. the dictionary being dropped in a rebuild).
    orgInDict = DBI::dbGetQuery(con,
        paste("SELECT count(DISTINCT organism) AS n FROM mimat",
              "WHERE organism IN (SELECT organism FROM organism)"))$n;
    orgTotal = DBI::dbGetQuery(con,
        "SELECT count(DISTINCT organism) AS n FROM mimat")$n;

    expect_true(orgInDict > 0);
    expect_true(orgInDict / orgTotal > 0.5,
                info = "less than half of mimat organism codes are in the organism dictionary");

})

test_that("helper views consumed by miRNAmeConverter exist", {

    ## miRNAmeConverter queries these views directly (not via select()), so a
    ## rebuild that drops them silently breaks checkMiRNAName() and
    ## assessMiRNASwappingMIMAT() in the consumer package.
    views = DBI::dbListTables(con);
    for (v in c("vw-mimat-mirna-unique", "vw-mimat-mirna-swapped-mimat")) {
        expect_true(v %in% views,
                    info = sprintf("missing helper view %s", v));
    }

    n_unique = DBI::dbGetQuery(con,
        "SELECT count(*) AS n FROM `vw-mimat-mirna-unique`")$n;
    expect_true(n_unique > 0);

})

test_that("current_version metadata is 23.1", {

    ## The consumer reads this via AnnotationDbi::dbmeta(con, 'current_version')
    ## and uses it as the default translation target. v23.1 is the latest
    ## release.
    cv = DBI::dbGetQuery(con,
        "SELECT value FROM metadata WHERE name = 'current_version'")$value;
    expect_equal(cv, "23.1");

})

####################################################
## Releases 23 and 23.1 (imported by data-raw/sqlite/import-23.R from the
## miRBase FASTA and GFF3 files)

q = function(sql) DBI::dbGetQuery(con, sql);

test_that("releases 23.0 and 23.1 have the row counts of the miRBase files", {

    ## mature.fa and hairpin.fa record counts of each release
    expect_equal(q("SELECT count(*) AS n FROM mimat WHERE version = 23.0")$n, 75539L);
    expect_equal(q("SELECT count(*) AS n FROM mimat WHERE version = 23.1")$n, 74463L);
    expect_equal(q("SELECT count(*) AS n FROM mi WHERE version = 23.0")$n, 47192L);
    expect_equal(q("SELECT count(*) AS n FROM mi WHERE version = 23.1")$n, 46603L);

})

test_that("23.1 is a separately imported release, not an alias of 23.0", {

    ## Unlike 22.1, miRBase 23.1 deleted and renamed entries.
    gone = q(paste("SELECT count(*) AS n FROM `vw-mimat-23.0`",
                   "WHERE accession NOT IN (SELECT accession FROM `vw-mimat-23.1`)"))$n;
    expect_gt(gone, 0);

})

test_that("mi.change for 23.x is relative to the previous release", {

    ## miRBase README: 8847 new hairpins in 23; 6 renamed in 23.1.
    n = function(v, ch) q(sprintf(
        "SELECT count(*) AS n FROM mi WHERE version = %s AND change = '%s'", v, ch))$n;
    expect_equal(n("23.0", "NEW"), 8847L);
    expect_equal(n("23.1", "NAME"), 6L);
    expect_equal(n("23.1", "NEW"), 0L);

})

test_that("every 23.x organism code is in the organism dictionary", {

    missing = q(paste("SELECT count(DISTINCT organism) AS n FROM mimat",
                      "WHERE version >= 23 AND organism NOT IN (SELECT organism FROM organism)"))$n;
    expect_equal(missing, 0L);

})

test_that("mi2mimat.source records where each link comes from", {

    expect_true("source" %in% DBI::dbListFields(con, "mi2mimat"));
    src = q("SELECT DISTINCT source FROM mi2mimat")$source;
    expect_setequal(src, c("miRBase", "gff3", "derived"));
    ## 6.0-22.0 come from the miRBase .xls files; 23.x from GFF3 or derived.
    expect_equal(q("SELECT count(*) AS n FROM mi2mimat WHERE version < 23 AND source != 'miRBase'")$n, 0L);
    expect_equal(q("SELECT count(*) AS n FROM mi2mimat WHERE version >= 23 AND source = 'miRBase'")$n, 0L);

})

test_that("every 23.x mature miRNA links to at least one precursor", {

    ## IN over a concatenated key: SQLite indexes the subquery result, whereas
    ## a correlated NOT EXISTS would scan the unindexed tables pairwise.
    unlinked = q(paste("SELECT count(*) AS n FROM mimat WHERE version >= 23",
                       "AND accession || '|' || version NOT IN",
                       "(SELECT accession_mimat || '|' || version FROM mi2mimat WHERE version >= 23)"))$n;
    expect_equal(unlinked, 0L);

})

test_that("23.x links point to existing mature and precursor rows", {

    dangling = q(paste("SELECT count(*) AS n FROM mi2mimat WHERE version >= 23 AND (",
                       "accession_mimat || '|' || version NOT IN",
                       "(SELECT accession || '|' || version FROM mimat WHERE version >= 23)",
                       "OR accession_mi || '|' || version NOT IN",
                       "(SELECT accession || '|' || version FROM mi WHERE version >= 23))"))$n;
    expect_equal(dangling, 0L);

})

test_that("human 23.x links come from the miRBase GFF3 annotation", {

    ## A handful of human matures are not placed on the genome (absent from
    ## hsa.gff3) and fall back to derived links; everything else is curated.
    src = q(paste("SELECT x.source, count(*) AS n FROM mi2mimat x JOIN mimat m",
                  "ON m.accession = x.accession_mimat AND m.version = x.version",
                  "WHERE x.version >= 23 AND m.organism = 'hsa' GROUP BY x.source"));
    n = setNames(src$n, src$source);
    expect_gt(n[["gff3"]], 6000L);
    expect_lt(n[["derived"]] / sum(n), 0.01);
    ## hsa-let-7a-5p is expressed from three paralogous loci
    hp = q(paste("SELECT h.name FROM mimat m",
                 "JOIN mi2mimat x ON x.accession_mimat = m.accession AND x.version = m.version",
                 "JOIN mi h ON h.accession = x.accession_mi AND h.version = x.version",
                 "WHERE m.version = 23.1 AND m.name = 'hsa-let-7a-5p' ORDER BY h.name"))$name;
    expect_equal(hp, c("hsa-let-7a-1", "hsa-let-7a-2", "hsa-let-7a-3"));

})

test_that("mi is a view that stores each precursor sequence once", {

    # data-raw/sqlite/mi-sequences.R: mi_entry + mi_sequence behind view mi,
    # which keeps the column order of the former mi table.
    expect_equal(q("SELECT type FROM sqlite_master WHERE name = 'mi'")$type, "view");
    expect_equal(q("PRAGMA table_info(mi)")$name,
                 c("accession", "name", "change", "sequence", "version", "organism"));
    s = q("SELECT COUNT(*) AS n, COUNT(DISTINCT sequence) AS u,
                  SUM(sequence IS NULL) AS nulls FROM mi_sequence");
    expect_equal(s$n, s$u);
    expect_equal(s$nulls, 0L);
    expect_equal(q("SELECT COUNT(*) AS n FROM mi_entry")$n,
                 q("SELECT COUNT(*) AS n FROM mi")$n);
    expect_equal(q(paste("SELECT COUNT(*) AS n FROM mi_entry WHERE sequence_id",
                         "NOT IN (SELECT sequence_id FROM mi_sequence)"))$n, 0L);
    expect_equal(q(paste("SELECT COUNT(*) AS n FROM mi_sequence WHERE sequence_id",
                         "NOT IN (SELECT sequence_id FROM mi_entry)"))$n, 0L);
    expect_equal(q("SELECT sequence FROM mi WHERE accession = 'MI0000114' AND version = 23.1")$sequence,
                 q("SELECT sequence FROM mi WHERE accession = 'MI0000114' AND version = 22.0")$sequence);

})

test_that("mi_xref holds the external links of id_mapping.tsv 23.1", {

    # data-raw/sqlite/import-xrefs.R
    expect_equal(q("PRAGMA table_info(mi_xref)")$name,
                 c("accession_mi", "database", "xref", "version"));
    n = q("SELECT database, COUNT(*) AS n FROM mi_xref GROUP BY database");
    expect_equal(setNames(n$n, n$database)[c("MirGeneDB", "EntrezGene", "RNAcentral",
                                             "HGNC", "MGI", "Rfam", "Reactome")],
                 c(MirGeneDB = 18445L, EntrezGene = 7669L, RNAcentral = 3811L,
                   HGNC = 1920L, MGI = 1182L, Rfam = 73L, Reactome = 54L));
    expect_equal(sum(n$n), 33154L);
    expect_equal(q(paste("SELECT COUNT(*) AS n FROM (SELECT DISTINCT accession_mi,",
                         "database, xref, version FROM mi_xref)"))$n, 33154L);
    expect_equal(q(paste("SELECT COUNT(*) AS n FROM mi_xref WHERE accession_mi IS NULL",
                         "OR database IS NULL OR xref IS NULL OR version IS NULL",
                         "OR accession_mi = '' OR database = '' OR xref = ''"))$n, 0L);

})

test_that("mi_xref belongs to the current release and links existing precursors", {

    expect_equal(q("SELECT DISTINCT version FROM mi_xref")$version,
                 as.numeric(q("SELECT value FROM metadata WHERE name = 'current_version'")$value));
    expect_equal(q(paste("SELECT COUNT(DISTINCT accession_mi) AS n FROM mi_xref",
                         "WHERE accession_mi NOT IN (SELECT accession FROM mi_entry)"))$n, 0L);
    # Hairpins retired before 23.1 keep their published links.
    expect_equal(q(paste("SELECT COUNT(DISTINCT accession_mi) AS n FROM mi_xref",
                         "WHERE accession_mi NOT IN",
                         "(SELECT accession FROM mi_entry WHERE version = 23.1)"))$n, 269L);
    let7 = q("SELECT database, xref FROM mi_xref WHERE accession_mi = 'MI0000060'");
    let7 = setNames(let7$xref, let7$database);
    expect_equal(let7[c("HGNC", "EntrezGene", "RNAcentral")],
                 c(HGNC = "31476", EntrezGene = "406881", RNAcentral = "URS00005EB5B7_9606"));

})

test_that("the database file stays under GitHub's 100 MiB file limit", {

    db = system.file("extdata", "miRBaseVersions.sqlite", package = "miRBaseVersions.db");
    expect_lt(file.size(db), 100 * 2^20);

})
