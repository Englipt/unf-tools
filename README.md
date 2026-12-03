# 1C:UNF Data Audit Tools

External data processors for reviewing and preparing 1C:UNF data before cleanup or migration. The processors operate in read-only mode and do not modify information-base data.

## Included processors

### Catalog Duplicate Finder

Detects potential duplicates in any catalog available in the current configuration.

Key features:

- normalized, case-insensitive name matching;
- optional punctuation and whitespace normalization;
- optional comparison by catalog code;
- product-name matching for short and extended pharmaceutical names;
- safeguards that preserve package sizes, dosage values, units, and article numbers;
- exclusion of deletion-marked items by default;
- grouped duplicate candidates;
- side-by-side comparison of two candidates;
- lookup of documents that reference the selected item;
- related product information, including batches, characteristics, units, specifications, barcodes, prices, supplier products, files, analogs, and complementary products;
- print forms and Excel export;
- read-only operation.

Ready-to-use file: `dist/ПоискДублейСправочников.epf`

### Catalog Attribute Audit

Calculates attribute fill rates and searches exported configuration sources for possible usage locations. Results are indexed by the `Catalog.Attribute` pair to prevent attributes with the same name in different catalogs from being mixed together.

An optional mode audits only user-defined additional attributes registered in the standard 1C:UNF `ДополнительныеРеквизитыИСведения` characteristic plan. No vendor configuration export is required. When source analysis is enabled, the processor also reports explicit mentions of each property's internal name in the current configuration export.

Ready-to-use file: `dist/АудитРеквизитовСправочников.epf`

See [README-audit.md](README-audit.md) for detailed usage and indexing instructions.

## Running a processor

1. Open a test copy of the 1C:UNF information base.
2. Select **File → Open** in 1C:Enterprise.
3. Choose the required `.epf` file from `dist`.
4. Confirm that the file comes from a trusted source.
5. Select a catalog and run the required audit.

The processors can also be registered through the **Additional Reports and Data Processors** subsystem.

## Building from source

Requirements:

- Windows;
- 1C:Enterprise platform 8.3.27.2214;
- PowerShell.

Build the duplicate finder:

```powershell
.\build.ps1
```

Build the attribute audit:

```powershell
.\build-audit.ps1
```

Both scripts build the external processors from the XML and BSL files stored under `src`.

## Repository contents

- `src/` — editable XML and BSL processor sources;
- `dist/` — ready-to-use EPF files;
- `build.ps1` — duplicate finder build script;
- `build-audit.ps1` — attribute audit build script;
- `source-index.ps1` — configuration source indexer used by the attribute audit;
- `rg.exe` — bundled ripgrep executable used by the source indexer;
- `README-audit.md` — detailed attribute audit documentation.

Test information bases, `.dt` dumps, full configuration exports, generated source indexes, logs, and local build databases are intentionally excluded from the repository.
