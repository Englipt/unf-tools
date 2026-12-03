param(
    [Parameter(Mandatory = $true)]
    [string]$SourceRoot,
    [string]$VendorRoot = "",
    [switch]$Force
)

$ErrorActionPreference = "Stop"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

$sourceRootItem = Get-Item -LiteralPath $SourceRoot
if (-not $sourceRootItem.PSIsContainer) {
    throw "Каталог исходников не найден: $SourceRoot"
}
$SourceRoot = $sourceRootItem.FullName.TrimEnd('\')
$catalogRoot = Join-Path $SourceRoot "Catalogs"
$configurationFile = Join-Path $SourceRoot "Configuration.xml"
if (-not (Test-Path -LiteralPath $catalogRoot) -or -not (Test-Path -LiteralPath $configurationFile)) {
    throw "В выбранной папке не найдена выгрузка конфигурации 1С: $SourceRoot"
}

$indexRoot = Join-Path $SourceRoot ".audit-index"
$detailsRoot = Join-Path $indexRoot "details"
$manifestFile = Join-Path $indexRoot "manifest.json"
$summaryFile = Join-Path $indexRoot "summary.tsv"
$statusFile = Join-Path $indexRoot "status.json"
$customAttributesFile = Join-Path $indexRoot "custom-attributes.tsv"
$patternFile = Join-Path $indexRoot "patterns.txt"
$catalogPatternFile = Join-Path $indexRoot "catalog-patterns.txt"
$patternChunksRoot = Join-Path $indexRoot "pattern-chunks"
$cancelFile = Join-Path $indexRoot "cancel.flag"
$indexVersion = 3

New-Item -ItemType Directory -Path $indexRoot -Force | Out-Null

function Write-Status {
    param([string]$State, [string]$Message, [int]$Matches = 0)
    $status = [ordered]@{
        state = $State
        message = $Message
        matches = $Matches
        updatedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    }
    [IO.File]::WriteAllText($statusFile, ($status | ConvertTo-Json -Compress), $utf8NoBom)
}

function Find-Ripgrep {
    $bundledRg = Join-Path $PSScriptRoot "rg.exe"
    if (Test-Path -LiteralPath $bundledRg -PathType Leaf) {
        return (Get-Item -LiteralPath $bundledRg).FullName
    }

    $command = Get-Command rg.exe -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }

    $codexBin = Join-Path $env:LOCALAPPDATA "OpenAI\Codex\bin"
    if (Test-Path -LiteralPath $codexBin) {
        $candidate = Get-ChildItem -LiteralPath $codexBin -Filter rg.exe -Recurse -File -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($candidate) { return $candidate.FullName }
    }
    throw "Не найден rg.exe. Поместите rg.exe рядом с source-index.ps1."
}

function Get-SourceSignature {
    param([string]$Root)

    $files = Get-ChildItem -LiteralPath $Root -Recurse -File -ErrorAction Stop |
        Where-Object { $_.Extension -eq ".bsl" -or $_.Extension -eq ".xml" }
    $measure = $files | Measure-Object Length -Sum -Maximum
    $latestTicks = 0L
    foreach ($file in $files) {
        if ($file.LastWriteTimeUtc.Ticks -gt $latestTicks) { $latestTicks = $file.LastWriteTimeUtc.Ticks }
    }
    return [ordered]@{
        fileCount = $files.Count
        totalBytes = [int64]$measure.Sum
        latestWriteTicks = $latestTicks
    }
}

$normalizedVendorRoot = ""
$vendorCatalogRoot = ""
$vendorConfigurationFile = ""

try {
	if (Test-Path -LiteralPath $cancelFile) { Remove-Item -LiteralPath $cancelFile -Force }
    if (-not [string]::IsNullOrWhiteSpace($VendorRoot)) {
        $vendorRootItem = Get-Item -LiteralPath $VendorRoot
        if (-not $vendorRootItem.PSIsContainer) {
            throw "Каталог типовой конфигурации не найден: $VendorRoot"
        }
        $normalizedVendorRoot = $vendorRootItem.FullName.TrimEnd('\')
        if ($normalizedVendorRoot.Equals($SourceRoot, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Рабочая и типовая конфигурации должны находиться в разных каталогах."
        }
        $vendorCatalogRoot = Join-Path $normalizedVendorRoot "Catalogs"
        $vendorConfigurationFile = Join-Path $normalizedVendorRoot "Configuration.xml"
        if (-not (Test-Path -LiteralPath $vendorCatalogRoot) -or
            -not (Test-Path -LiteralPath $vendorConfigurationFile)) {
            throw "В выбранной папке не найдена выгрузка типовой конфигурации 1С: $normalizedVendorRoot"
        }
    }
    Write-Status "running" "Проверяется состояние исходников"
    $signature = Get-SourceSignature -Root $SourceRoot
    $vendorSignature = if ($normalizedVendorRoot) {
        Get-SourceSignature -Root $normalizedVendorRoot
    } else {
        [ordered]@{ fileCount = 0; totalBytes = [int64]0; latestWriteTicks = [int64]0 }
    }
    if (-not $Force -and (Test-Path -LiteralPath $manifestFile) -and (Test-Path -LiteralPath $summaryFile)) {
        $oldManifest = Get-Content -LiteralPath $manifestFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($oldManifest.indexVersion -eq $indexVersion -and
            $oldManifest.fileCount -eq $signature.fileCount -and
            $oldManifest.totalBytes -eq $signature.totalBytes -and
            $oldManifest.latestWriteTicks -eq $signature.latestWriteTicks -and
            $oldManifest.vendorRoot -eq $normalizedVendorRoot -and
            $oldManifest.vendorFileCount -eq $vendorSignature.fileCount -and
            $oldManifest.vendorTotalBytes -eq $vendorSignature.totalBytes -and
            $oldManifest.vendorLatestWriteTicks -eq $vendorSignature.latestWriteTicks -and
            (-not $normalizedVendorRoot -or (Test-Path -LiteralPath $customAttributesFile))) {
            Write-Status "completed" "Исходники не изменились, используется готовый индекс"
            Write-Output "Индекс актуален: $indexRoot"
            exit 0
        }
    }

    Write-Status "running" "Собирается перечень реквизитов справочников"
    $attributeNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $catalogAttributes = @{}
    $catalogsByAttribute = @{}
    $attributeDefinitionCount = 0
    foreach ($catalogFile in Get-ChildItem -LiteralPath $catalogRoot -File -Filter "*.xml") {
        $catalogName = [IO.Path]::GetFileNameWithoutExtension($catalogFile.Name)
        $attributesOfCatalog = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        $catalogAttributes[$catalogName] = $attributesOfCatalog
        $catalogText = [IO.File]::ReadAllText($catalogFile.FullName)
        $matches = [regex]::Matches($catalogText, '(?s)<Attribute\s+uuid="[^"]+">\s*<Properties>\s*<Name>([^<]+)</Name>')
        foreach ($match in $matches) {
            $attributeName = $match.Groups[1].Value
            if ($attributesOfCatalog.Add($attributeName)) {
                [void]$attributeNames.Add($attributeName)
                if (-not $catalogsByAttribute.ContainsKey($attributeName)) {
                    $catalogsByAttribute[$attributeName] = New-Object System.Collections.Generic.List[string]
                }
                $catalogsByAttribute[$attributeName].Add($catalogName)
                $attributeDefinitionCount++
            }
        }
    }

    $customAttributeLines = New-Object System.Collections.Generic.List[string]
    $customAttributeLines.Add("Catalog`tAttribute")
    if ($normalizedVendorRoot) {
        Write-Status "running" "Сравниваются реквизиты с типовой конфигурацией"
        $vendorCatalogAttributes = @{}
        foreach ($vendorCatalogFile in Get-ChildItem -LiteralPath $vendorCatalogRoot -File -Filter "*.xml") {
            $vendorCatalogName = [IO.Path]::GetFileNameWithoutExtension($vendorCatalogFile.Name)
            $vendorAttributes = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            $vendorCatalogAttributes[$vendorCatalogName] = $vendorAttributes
            $vendorCatalogText = [IO.File]::ReadAllText($vendorCatalogFile.FullName)
            $vendorMatches = [regex]::Matches($vendorCatalogText, '(?s)<Attribute\s+uuid="[^"]+">\s*<Properties>\s*<Name>([^<]+)</Name>')
            foreach ($vendorMatch in $vendorMatches) {
                [void]$vendorAttributes.Add($vendorMatch.Groups[1].Value)
            }
        }

        foreach ($catalogName in ($catalogAttributes.Keys | Sort-Object)) {
            foreach ($attributeName in ($catalogAttributes[$catalogName] | Sort-Object)) {
                if (-not $vendorCatalogAttributes.ContainsKey($catalogName) -or
                    -not $vendorCatalogAttributes[$catalogName].Contains($attributeName)) {
                    $customAttributeLines.Add($catalogName + "`t" + $attributeName)
                }
            }
        }
    }
    [IO.File]::WriteAllLines($customAttributesFile, $customAttributeLines, $utf8NoBom)

    $patterns = New-Object System.Collections.Generic.List[string]
    foreach ($catalogName in $catalogAttributes.Keys) {
        foreach ($attributeName in $catalogAttributes[$catalogName]) {
            $catalogAttributePattern = '[\p{L}\p{N}_]*' + [regex]::Escape($catalogName) `
                + '[\p{L}\p{N}_]*\.' + [regex]::Escape($attributeName) + '([^\p{L}\p{N}_]|$)'
            $patterns.Add($catalogAttributePattern)
        }
    }
    [IO.File]::WriteAllLines($patternFile, $patterns, $utf8NoBom)

    if (Test-Path -LiteralPath $patternChunksRoot) {
        $resolvedChunks = [IO.Path]::GetFullPath($patternChunksRoot)
        $resolvedIndex = [IO.Path]::GetFullPath($indexRoot)
        if (-not $resolvedChunks.StartsWith($resolvedIndex, [StringComparison]::OrdinalIgnoreCase) -or
            -not $resolvedChunks.EndsWith(".audit-index\pattern-chunks", [StringComparison]::OrdinalIgnoreCase)) {
            throw "Отказ от очистки неожиданного каталога: $resolvedChunks"
        }
        Remove-Item -LiteralPath $resolvedChunks -Recurse -Force
    }
    New-Item -ItemType Directory -Path $patternChunksRoot -Force | Out-Null
    $patternChunkFiles = New-Object System.Collections.Generic.List[string]
    $patternChunkSize = 750
    for ($offset = 0; $offset -lt $patterns.Count; $offset += $patternChunkSize) {
        $chunkCount = [Math]::Min($patternChunkSize, $patterns.Count - $offset)
        $chunkFile = Join-Path $patternChunksRoot (("patterns-{0:D3}.txt" -f $patternChunkFiles.Count))
        [IO.File]::WriteAllLines($chunkFile, $patterns.GetRange($offset, $chunkCount), $utf8NoBom)
        $patternChunkFiles.Add($chunkFile)
    }

    $catalogPatterns = New-Object System.Collections.Generic.List[string]
    foreach ($attributeName in $attributeNames) {
        $catalogPatterns.Add("." + $attributeName)
        $catalogPatterns.Add('"' + $attributeName + '"')
    }
    [IO.File]::WriteAllLines($catalogPatternFile, $catalogPatterns, $utf8NoBom)

    if (Test-Path -LiteralPath $detailsRoot) {
        $resolvedDetails = [IO.Path]::GetFullPath($detailsRoot)
        $resolvedIndex = [IO.Path]::GetFullPath($indexRoot)
        if (-not $resolvedDetails.StartsWith($resolvedIndex, [StringComparison]::OrdinalIgnoreCase) -or
            -not $resolvedDetails.EndsWith(".audit-index\details", [StringComparison]::OrdinalIgnoreCase)) {
            throw "Отказ от очистки неожиданного каталога: $resolvedDetails"
        }
        Remove-Item -LiteralPath $resolvedDetails -Recurse -Force
    }
    New-Item -ItemType Directory -Path $detailsRoot -Force | Out-Null

    $summary = @{}
    $detailRows = @{}
    foreach ($catalogName in $catalogAttributes.Keys) {
        foreach ($attributeName in $catalogAttributes[$catalogName]) {
            $resultKey = $catalogName + "`t" + $attributeName
            $summary[$resultKey] = [ordered]@{
                Code = 0; Queries = 0; Forms = 0; Reports = 0; Documents = 0; Exchanges = 0; Total = 0
            }
            $detailRows[$resultKey] = New-Object System.Collections.Generic.List[object]
        }
    }

    $rg = Find-Ripgrep
    $tokenRegex = New-Object regex '(?<=\.)[\p{L}_][\p{L}\p{N}_]*|(?<=")[\p{L}_][\p{L}\p{N}_]*(?=")', ([Text.RegularExpressions.RegexOptions]::Compiled)
    $receiverRegexByAttribute = @{}
    foreach ($attributeName in $attributeNames) {
        $receiverPattern = '([\p{L}_][\p{L}\p{N}_]*)\.' + [regex]::Escape($attributeName) + '(?![\p{L}\p{N}_])'
        $receiverRegexByAttribute[$attributeName] = New-Object regex $receiverPattern, ([Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }
    $lineRegex = New-Object regex '^(.*?):(\d+):(.*)$', ([Text.RegularExpressions.RegexOptions]::Compiled)
    $processedMatches = 0
    $lastStatusUpdate = [DateTime]::UtcNow

    Push-Location $SourceRoot
    try {
        $rgRuns = @()
        foreach ($patternChunkFile in $patternChunkFiles) {
            $rgRuns += ,@(
                "--no-heading", "--line-number", "--color", "never", "--encoding", "utf-8",
                "--file", $patternChunkFile, "--glob", "*.bsl", "--glob", "*.xml",
                "--glob", "!Catalogs/**", "--", "."
            )
        }
        $rgRuns += ,@(
            "--no-heading", "--line-number", "--color", "never", "--encoding", "utf-8",
            "--fixed-strings", "--file", $catalogPatternFile,
            "--glob", "*.bsl", "--glob", "*.xml", "--", "Catalogs"
        )
        $seenExternalLines = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
        $runNumber = 0
        foreach ($rgArgs in $rgRuns) {
            & $rg @rgArgs 2> (Join-Path $indexRoot "rg-errors.log") | ForEach-Object {
			if (Test-Path -LiteralPath $cancelFile) { throw "Индексирование отменено пользователем" }
            if ($runNumber -lt $patternChunkFiles.Count -and -not $seenExternalLines.Add($_)) { return }
            $parsed = $lineRegex.Match($_)
            if (-not $parsed.Success) { return }
            $relativePath = $parsed.Groups[1].Value.TrimStart('.', '\', '/')
            $lineNumber = [int]$parsed.Groups[2].Value
            $lineText = $parsed.Groups[3].Value
            $normalizedPath = $relativePath.Replace('/', '\')
            $lowerPath = $normalizedPath.ToLowerInvariant()
            $upperLine = $lineText.ToUpperInvariant()

            if ($lowerPath -match '(^|\\)(exchangeplans|webservices|httpservices|xdtopackages)\\') {
                $category = "Обмены"
            } elseif ($lowerPath -match '(^|\\)reports\\' -or $lowerPath.Contains("datacompositionschema")) {
                $category = "Отчеты"
            } elseif ($lowerPath -match '(^|\\)documents\\') {
                $category = "Документы"
            } elseif ($lowerPath -match '(^|\\).*\\forms\\') {
                $category = "Формы"
            } elseif ($upperLine -match 'ВЫБРАТЬ|ГДЕ|СОЕДИНЕНИЕ') {
                $category = "Запросы"
            } else {
                $category = "Код"
            }

            $parts = $normalizedPath.Split('\')
            $objectName = if ($parts.Count -ge 2) { $parts[0] + "." + $parts[1].Replace(".xml", "") } else { $normalizedPath }
            $pathCatalog = $null
            if ($parts.Count -ge 2 -and $parts[0].Equals("Catalogs", [StringComparison]::OrdinalIgnoreCase)) {
                $pathCatalog = $parts[1].Replace(".xml", "")
            }
            $lineAttributes = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($tokenMatch in $tokenRegex.Matches($lineText)) {
                $candidate = $tokenMatch.Value
                if ($attributeNames.Contains($candidate)) { [void]$lineAttributes.Add($candidate) }
            }

            foreach ($attributeName in $lineAttributes) {
                $attributeCatalogs = $catalogsByAttribute[$attributeName]
                $matchedCatalogs = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

                if ($pathCatalog -and $catalogAttributes.ContainsKey($pathCatalog) -and
                    $catalogAttributes[$pathCatalog].Contains($attributeName)) {
                    [void]$matchedCatalogs.Add($pathCatalog)
                } else {
                    foreach ($receiverMatch in $receiverRegexByAttribute[$attributeName].Matches($lineText)) {
                        $receiver = $receiverMatch.Groups[1].Value
                        $exactCatalog = $null
                        foreach ($candidateCatalog in $attributeCatalogs) {
                            if ($receiver.Equals($candidateCatalog, [StringComparison]::OrdinalIgnoreCase)) {
                                $exactCatalog = $candidateCatalog
                                break
                            }
                        }
                        if ($exactCatalog) {
                            [void]$matchedCatalogs.Add($exactCatalog)
                            continue
                        }

                        $longestCatalog = $null
                        foreach ($candidateCatalog in $attributeCatalogs) {
                            if ($receiver.IndexOf($candidateCatalog, [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
                                ($null -eq $longestCatalog -or $candidateCatalog.Length -gt $longestCatalog.Length)) {
                                $longestCatalog = $candidateCatalog
                            }
                        }
                        if ($longestCatalog) { [void]$matchedCatalogs.Add($longestCatalog) }
                    }

                    if ($matchedCatalogs.Count -eq 0 -and $attributeCatalogs.Count -eq 1) {
                        [void]$matchedCatalogs.Add($attributeCatalogs[0])
                    }
                }

                foreach ($matchedCatalog in $matchedCatalogs) {
                    $resultKey = $matchedCatalog + "`t" + $attributeName
                    $item = $summary[$resultKey]
                    switch ($category) {
                        "Код"       { $item.Code++ }
                        "Запросы"   { $item.Queries++ }
                        "Формы"     { $item.Forms++ }
                        "Отчеты"    { $item.Reports++ }
                        "Документы" { $item.Documents++ }
                        "Обмены"    { $item.Exchanges++ }
                    }
                    $item.Total++
                    if ($detailRows[$resultKey].Count -lt 300) {
                        $detailRows[$resultKey].Add([pscustomobject]@{
                            Category = $category
                            Object = $objectName
                            File = $normalizedPath
                            Line = $lineNumber
                            Fragment = ($lineText -replace "`t", " " -replace "`r|`n", " ").Trim()
                        })
                    }
                }
            }

            $processedMatches++
            if (([DateTime]::UtcNow - $lastStatusUpdate).TotalSeconds -ge 2) {
                Write-Status "running" "Индексируются найденные строки" $processedMatches
                $lastStatusUpdate = [DateTime]::UtcNow
            }
            }
            $rgExitCode = $LASTEXITCODE
            if ($rgExitCode -ne 0 -and $rgExitCode -ne 1) {
                throw "rg завершился с кодом $rgExitCode"
            }
            $runNumber++
        }
    } finally {
        Pop-Location
    }

    Write-Status "running" "Записывается индекс" $processedMatches
    $summaryLines = New-Object System.Collections.Generic.List[string]
    $summaryLines.Add("Catalog`tAttribute`tCode`tQueries`tForms`tReports`tDocuments`tExchanges`tTotal")
    foreach ($catalogName in ($catalogAttributes.Keys | Sort-Object)) {
        $catalogDetailsRoot = Join-Path $detailsRoot $catalogName
        New-Item -ItemType Directory -Path $catalogDetailsRoot -Force | Out-Null
        foreach ($attributeName in ($catalogAttributes[$catalogName] | Sort-Object)) {
            $resultKey = $catalogName + "`t" + $attributeName
            $item = $summary[$resultKey]
            $summaryLines.Add(($catalogName, $attributeName, $item.Code, $item.Queries, $item.Forms, $item.Reports,
                $item.Documents, $item.Exchanges, $item.Total) -join "`t")

            $detailFile = Join-Path $catalogDetailsRoot ($attributeName + ".tsv")
            $detailLines = New-Object System.Collections.Generic.List[string]
            $detailLines.Add("Category`tObject`tFile`tLine`tFragment")
            foreach ($row in $detailRows[$resultKey]) {
                $detailLines.Add(($row.Category, $row.Object, $row.File, $row.Line, $row.Fragment) -join "`t")
            }
            [IO.File]::WriteAllLines($detailFile, $detailLines, $utf8NoBom)
        }
    }
    [IO.File]::WriteAllLines($summaryFile, $summaryLines, $utf8NoBom)

    $configurationText = [IO.File]::ReadAllText($configurationFile)
    $versionMatch = [regex]::Match($configurationText, '<Version>([^<]+)</Version>')
    $vendorVersion = ""
    if ($normalizedVendorRoot) {
        $vendorConfigurationText = [IO.File]::ReadAllText($vendorConfigurationFile)
        $vendorVersionMatch = [regex]::Match($vendorConfigurationText, '<Version>([^<]+)</Version>')
        if ($vendorVersionMatch.Success) { $vendorVersion = $vendorVersionMatch.Groups[1].Value }
    }
    $manifest = [ordered]@{
        indexVersion = $indexVersion
        generatedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        configurationVersion = $(if ($versionMatch.Success) { $versionMatch.Groups[1].Value } else { "" })
        sourceRoot = $SourceRoot
        fileCount = $signature.fileCount
        totalBytes = $signature.totalBytes
        latestWriteTicks = $signature.latestWriteTicks
        vendorRoot = $normalizedVendorRoot
        vendorConfigurationVersion = $vendorVersion
        vendorFileCount = $vendorSignature.fileCount
        vendorTotalBytes = $vendorSignature.totalBytes
        vendorLatestWriteTicks = $vendorSignature.latestWriteTicks
        attributeDefinitions = $attributeDefinitionCount
        customAttributeDefinitions = [Math]::Max(0, $customAttributeLines.Count - 1)
        uniqueAttributeNames = $attributeNames.Count
        matchedLines = $processedMatches
    }
    [IO.File]::WriteAllText($manifestFile, ($manifest | ConvertTo-Json), $utf8NoBom)
    Write-Status "completed" "Индекс построен" $processedMatches
    Write-Output "Индекс построен: $indexRoot"
} catch {
	if ($_.Exception.Message -like "*отменено пользователем*") {
		Write-Status "cancelled" $_.Exception.Message
	} else {
		Write-Status "error" $_.Exception.Message
	}
    throw
}
