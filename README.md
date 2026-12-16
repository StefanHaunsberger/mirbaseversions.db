# miRBaseVersions.db

A Bioconductor-style annotation R package shipping mature miRNA names from
**25 miRBase release versions** (6.0 through 23.1). Exposed through the
standard `AnnotationDbi` `select` interface so it plugs in alongside any
other annotation package.

Use it to translate or reconcile mature miRNA accessions and names across
miRBase versions — e.g. mapping a legacy `MIMAT` accession to its current
v23.1 name, or pulling the full per-version naming history of a miRNA.

## Installation

```r
# install.packages("BiocManager")
BiocManager::install("AnnotationDbi")          # required dependency

# install miRBaseVersions.db from source
# R CMD INSTALL miRBaseVersions.db
```

Runtime dependencies: `AnnotationDbi`, `DBI`, `RSQLite`, `methods`, `gtools`.

## Quick start

```r
library(miRBaseVersions.db)

# What can I query?
keytypes(miRBaseVersions.db)
#>  [1] "MIMAT"         "VW-MIMAT-10.0" "VW-MIMAT-10.1" ... "VW-MIMAT-9.2"

columns(miRBaseVersions.db)
#> [1] "ACCESSION" "NAME" "ORGANISM" "SEQUENCE" "VERSION"

# Full naming history of one mature miRNA across every release
select(miRBaseVersions.db,
       keys    = "MIMAT0000092",
       keytype = "MIMAT",
       columns = c("ACCESSION", "NAME", "VERSION"))

# Just the names present in the current release
keys(miRBaseVersions.db, keytype = "VW-MIMAT-23.1")[1:5]
```

The `MIMAT` keytype searches across every version. Each `VW-MIMAT-<X.Y>`
keytype is a per-release SQL view that filters down to one version.

## Versions covered

| miRBase version | Mature entries | Released |
|----------------:|---------------:|---------:|
| 6.0  |  1,591 | 04/05 |
| 7.1  |  3,101 | 10/05 |
| 8.0  |  3,228 | 02/06 |
| 8.1  |  3,684 | 05/06 |
| 8.2  |  3,834 | 07/06 |
| 9.0  |  4,167 | 10/06 |
| 9.1  |  4,274 | 02/07 |
| 9.2  |  4,430 | 05/07 |
| 10.0 |  5,395 | 08/07 |
| 10.1 |  5,718 | 12/07 |
| 11.0 |  6,703 | 04/08 |
| 12.0 |  9,110 | 09/08 |
| 13.0 | 10,097 | 03/09 |
| 14.0 | 11,663 | 09/09 |
| 15.0 | 15,632 | 04/10 |
| 16.0 | 17,341 | 08/10 |
| 17.0 | 19,724 | 04/11 |
| 18.0 | 21,643 | 11/11 |
| 19.0 | 25,141 | 08/12 |
| 20.0 | 30,424 | 06/13 |
| 21.0 | 35,828 | 06/14 |
| 22.0 | 48,885 | 03/18 |
| 22.1 | 48,885 | 10/18 |
| 23.0 | 75,539 | 08/26 |
| 23.1 | 74,463 | 09/26 |

329 organisms in total.

**Note on v22.1.** miRBase 22.1 only updated the high-confidence subset
(which this package does not model); sequences, accessions and names are
unchanged from v22.0. The `VW-MIMAT-22.1` keytype is therefore a
relabelled alias view over `VW-MIMAT-22.0` rather than a separately
ingested release. Querying it yields the same rows as v22.0 with
`VERSION = 22.1`.

**Note on 23 and 23.1.** Both are imported as separate releases: 23.1
deleted 1,078 misannotated mature sequences and renamed a few entries.
miRBase no longer distributes the per-release `.xls` files, so they were
imported from `mature.fa`, `hairpin.fa` and the `genomes/*.gff3` files
(script: `data-raw/sqlite/import-23.R`). miRBase 22.2 is not included:
its files are not downloadable from miRBase.

**Mature-to-precursor links.** The `mi2mimat` table links each mature
miRNA to its precursor(s). Its `source` column says where a link comes
from: `miRBase` (releases 6.0–22.0, from the miRBase release files),
`gff3` (23.x, the miRBase genome annotation of 31 species) or `derived`
(23.x, all other species: the mature sequence occurs in the precursor
and the names follow the miRBase naming scheme). On release 22 the
derived rule reproduces 52,948 of the 52,949 curated links, with 0.3%
extra links between identical sequences of paralogous precursors.

**Precursors.** `mi` is a view over the tables `mi_entry` and
`mi_sequence`, which store each hairpin sequence once instead of once per
release. Query `mi` as before: it has the same columns.

**Links to external databases.** The table `mi_xref` (`accession_mi`,
`database`, `xref`, `version`) holds the links from precursors to other
databases that miRBase publishes in `id_mapping.tsv`, for the latest
release (23.1) only (script: `data-raw/sqlite/import-xrefs.R`). About half
of the 23.1 hairpins have links; IDs are stored as published, so HGNC and
MGI IDs are bare numbers. Mature miRNAs reach their links through
`mi2mimat`. Join by accession: a few hairpins retired before 23.1 keep
their links, and some of their names now belong to other hairpins.

| Database | Links | Example (hsa-mir-21, MI0000077) |
|---|---|---|
| MirGeneDB | 18,445 | Hsa-Mir-21 |
| EntrezGene | 7,669 | 406991 |
| RNAcentral | 3,811 | URS00000AF93C_9606 |
| HGNC | 1,920 | 31586 |
| MGI | 1,182 | (mouse only) |
| Rfam | 73 | RF00027 (hsa-let-7a-1) |
| Reactome | 54 | R-HSA-5432789 |

## Documentation

A worked-examples vignette is included with the package:

```r
vignette("miRBaseVersions.db-vignette")
```

## License

Artistic-2.0
