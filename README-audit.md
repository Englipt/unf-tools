# 1C:UNF Catalog Attribute Audit

An external data processor for evaluating catalog attributes before migrating data to a new information base. The processor reads metadata and catalog data but does not write to the information base.

## What it checks

- every regular attribute of the selected catalog;
- the total number of catalog items;
- how many items contain a non-empty value for each attribute;
- the fill percentage for each attribute;
- possible references in BSL modules and XML configuration sources;
- separate counters for code, queries, forms, reports, documents, and data exchanges;
- source file, line number, configuration object, and matching fragment;
- a preliminary migration recommendation;
- summary export to Excel.

Source analysis is static and heuristic. It identifies likely usage locations, not a formal runtime dependency graph.

## Audit modes

### Selected catalog

Collects fill statistics for one catalog and attaches indexed source usage results. Select a result row and click **Show locations** to view the source details.

### All catalogs

Collects fill statistics for every catalog. When source analysis is enabled, the existing index is applied to every `Catalog.Attribute` pair without rescanning the configuration from 1C.

This mode may take a long time in a large information base because it reads catalog data for every attribute.

### Additional attributes only

Enable **Show only additional attributes** to audit properties created through the standard 1C:UNF additional attributes subsystem. Definitions and catalog assignments are read from `ДополнительныеРеквизитыИСведения` and `НаборыДополнительныхРеквизитовИСведений`. Filled-value statistics are calculated from each catalog's `ДополнительныеРеквизиты` tabular section. If source analysis is enabled, the processor performs a focused scan for explicit mentions of each property's internal name.

This mode does not require a vendor configuration export. It is intentionally different from detecting attributes added directly to configuration metadata by a developer.

## Source index

Large 1C configuration exports contain tens of thousands of files. The audit therefore uses `source-index.ps1` to build a reusable index in the `.audit-index` subdirectory of the selected configuration export.

The indexer uses `rg.exe` (ripgrep) for fast source scanning. The distributable setup must keep `rg.exe` in the same directory as `source-index.ps1`. The bundled executable is used automatically, so Codex or a separate ripgrep installation is not required on the target computer.

The current index format stores results separately for each `Catalog.Attribute` pair. For example, `Номенклатура.Артикул` is not mixed with an attribute named `Артикул` in another catalog.

Matching rules:

- explicit references such as `Номенклатура.Артикул` are included;
- derived receivers such as `ВременнаяТаблицаНоменклатура.Артикул` are included;
- references inside the selected catalog's own forms and modules are associated by source path;
- ambiguous expressions such as `Товары.Артикул`, whose receiver type cannot be established from the source line, are excluded.

Index controls:

- **Update index** checks the configuration export signature and rebuilds only when required;
- **Rebuild completely** creates the index from scratch;
- **Cancel** requests cancellation of a running full rebuild.

For the tested 1C:UNF 3.0.6.210 configuration, the export contains 52,514 BSL/XML files and 3,421 unique attribute names. The first full build takes several minutes. Reusing an unchanged index is much faster.

## Usage

1. Export the 1C configuration to files using 1C:Configurator.
2. Open `dist/АудитРеквизитовСправочников.epf` in a test information base.
3. Select a catalog or enable the all-catalogs mode.
4. Enable source analysis when source usage information is required.
5. Select the root directory of the exported configuration. In this development workspace it is named `unf_test_config`.
6. Make sure `source-index.ps1` and `rg.exe` are stored together in the parent directory of the configuration export.
7. Enable **Show only additional attributes** when the audit must use the properties registered in the standard 1C:UNF additional attributes subsystem.
8. Click **Update index** if the ordinary metadata-attribute source index does not exist or the configuration export has changed. Additional-attribute direct mentions are scanned automatically when their audit runs.
9. Accept the 1C security warning only when `source-index.ps1` comes from this trusted project. The processor starts local `powershell.exe` to run the indexer.
10. Click **Run audit**.
11. Select an ordinary metadata attribute and click **Show locations** to view possible source usages.
12. Use **Export to Excel** when a migration review table is required.

## Result columns

- **Total items** — number of items in the selected catalog;
- **Filled** — number of items with a non-empty attribute value;
- **Filled, %** — percentage of catalog items with a value;
- **Code / Queries / Forms / Reports / Documents / Exchanges** — categorized possible source usages;
- **Usage locations** — total categorized source matches;
- **Recommendation** — preliminary migration guidance based on data and source usage.

Use **Filled % ↑** or **Filled % ↓** to sort the result table by fill percentage. Attribute name is used as a stable secondary sort key.

## Limitations

- Static analysis cannot reliably resolve every dynamically constructed query or runtime type.
- For additional attributes, source counts represent exact, identifier-bounded mentions of the property's internal name. They are useful evidence, but can include unrelated identifiers with the same name.
- Additional attributes are often accessed through a generic runtime mechanism. Such generic subsystem code cannot be assigned to an individual property and therefore is not included in that property's source counts.
- Strict catalog filtering intentionally excludes ambiguous aliases to avoid assigning another object's field to the selected catalog.
- A zero usage count is supporting evidence, not absolute proof that an attribute is never accessed at runtime.
- Migration decisions should combine fill statistics, indexed source results, business-owner confirmation, and integration testing.

## Building

Run:

```powershell
.\build-audit.ps1
```

The script uses 1C:Enterprise platform 8.3.27.2214 and builds `dist/АудитРеквизитовСправочников.epf` from the XML and BSL source files.
