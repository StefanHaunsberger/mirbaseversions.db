# Create the per-release mimat views, the helper views used by
# miRNAmeConverter and the current_version metadata row.
# Idempotent. Run from the repository root:
#   Rscript data-raw/sqlite/creating-views.R
# (data-raw/sqlite/import-23.R sources it after importing a release.)
#
# Author: stefanhaunsberger
###############################################################################


library(DBI);
library(RSQLite);
uri = file.path("inst", "extdata", "miRBaseVersions.sqlite");
if (!file.exists(uri)) stop("Run from the repository root (", uri, " not found).");
db = dbConnect(SQLite(), dbname = uri);

####################################################

## Create mimat table views for the versions respectively

# Read versions
df.version = dbReadTable(db, "version");
# v22.1 is handled separately as an alias of v22.0 (see below); skip it in the
# per-version loop so the alias definition is not shadowed by an empty view.
versions.standard = df.version$number[df.version$number != 22.1];
# Submit create-view-query (idempotent — safe to re-run against an existing DB)
invisible(sapply(versions.standard, function (version) {
					dbExecute(conn = db,
							sprintf(
"CREATE VIEW IF NOT EXISTS [vw-mimat-%2.1f] AS
	SELECT *
	FROM mimat
	WHERE version == %2.1f;", version, version));
				}));

## v22.1 is exposed as an alias of v22.0. miRBase 22.1 only updated the
## high-confidence subset (which this package does not model); sequences,
## accessions and names are unchanged from v22.0.
dbExecute(conn = db,
"CREATE VIEW IF NOT EXISTS [vw-mimat-22.1] AS
	SELECT accession, name, sequence, 22.1 AS version, organism
	FROM mimat
	WHERE version == 22.0;");


#sapply(df.version$number, function (version) {
#			sprintf(
#					"CREATE VIEW [vw-mimat-%2.1f] AS
#							SELECT *
#							FROM mimat
#							WHERE version == %2.1f;"
#					, version, version);
#		})

#sapply(as.character(df.version$number), function (version) {
#			sprintf(
#"CREATE VIEW [vw-mimat-%s] AS
#	SELECT *
#	FROM mimat
#	WHERE version == %s;"
#			, version, version);
#		})
#
#sapply(as.character(df.version$number), function (version) {
#			paste0("CREATE VIEW [vw-mimat-", version, "] AS \nSELECT * \nFROM mimat \nWHERE version == ", version, ";");
#		})

####################################################

####################################################

## Create unique miRNA view
dbExecute(conn = db,
"CREATE VIEW IF NOT EXISTS [vw-mimat-mirna-unique] AS
	SELECT DISTINCT name
   FROM mimat;");





####################################################

## Create view of miRNAs that swapped MIMAT among versions
dbExecute(conn = db,
"CREATE VIEW IF NOT EXISTS [vw-mimat-mirna-swapped-mimat] AS
	SELECT name FROM (
		SELECT name, count(*) as frequency FROM (
			SELECT DISTINCT accession, name FROM mimat
		)
	GROUP BY name)
	WHERE frequency > 1;");

####################################################

## Precursors: `mi` is a view over mi_entry + mi_sequence, which store each
## hairpin sequence once (see data-raw/sqlite/mi-sequences.R, which does the
## migration). Same columns and order as the former `mi` table.
if (DBI::dbExistsTable(db, "mi_entry")) {
dbExecute(conn = db,
"CREATE VIEW IF NOT EXISTS mi AS
	SELECT e.accession, e.name, e.change, s.sequence, e.version, e.organism
	FROM mi_entry e
	JOIN mi_sequence s ON s.sequence_id = e.sequence_id;");
}

####################################################

## Write/refresh the `current_version` metadata row consumed by the companion
## package miRNAmeConverter via AnnotationDbi::dbmeta(con, "current_version").
## The metadata table itself is created by AnnotationDbi::loadDb; this row is
## custom and must be set explicitly here.
dbExecute(conn = db,
"INSERT OR REPLACE INTO metadata (name, value) VALUES ('current_version', '23.1');");


				
				
				
				
# Close connection to db
dbDisconnect(db);
