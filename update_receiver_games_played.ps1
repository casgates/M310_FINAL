$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$sourcePath = Join-Path $root 'Player_Stats_Success_Receiving_2023-25.csv'
$playsPath = Join-Path $root 'player_play.csv'
$gamesPath = Join-Path $root 'games.csv'
$backupPath = Join-Path $root 'Player_Stats_Success_Receiving_2023-25_preGameCounts_backup.csv'
$tempPath = Join-Path $root 'Player_Stats_Success_Receiving_2023-25.games.tmp.csv'

$source = @(Import-Csv -LiteralPath $sourcePath)
$idSet = @{}
foreach ($row in $source) { $idSet[[string]$row.nfl_id] = $true }

$seasonByGameId = @{}
foreach ($game in (Import-Csv -LiteralPath $gamesPath)) {
    if ([string]$game.season_type -match '(?i)^(REG|POST)$' -and [int]$game.season -in @(2023,2024,2025)) {
        $seasonByGameId[[string]$game.game_id] = [int]$game.season
    }
}

$gamesBySeasonById = @{}
foreach ($row in $source) {
    $id = [string]$row.nfl_id
    $gamesBySeasonById[$id] = @{
        2023 = [System.Collections.Generic.HashSet[string]]::new()
        2024 = [System.Collections.Generic.HashSet[string]]::new()
        2025 = [System.Collections.Generic.HashSet[string]]::new()
    }
}

$playRows = 0
$matchedRows = 0
foreach ($play in (Import-Csv -LiteralPath $playsPath)) {
    $playRows++
    $id = [string]$play.nfl_id
    $gameId = [string]$play.game_id
    if (-not $idSet.ContainsKey($id) -or -not $seasonByGameId.ContainsKey($gameId)) { continue }
    $season = $seasonByGameId[$gameId]
    [void]$gamesBySeasonById[$id][$season].Add($gameId)
    $matchedRows++
}

if (-not (Test-Path -LiteralPath $backupPath)) { Copy-Item -LiteralPath $sourcePath -Destination $backupPath }

$updated = [System.Collections.Generic.List[object]]::new()
foreach ($row in $source) {
    $id = [string]$row.nfl_id
    $out = [ordered]@{}
    foreach ($property in $row.PSObject.Properties) {
        if ($property.Name -eq 'games_played') {
            $out[$property.Name] = $property.Value
            $out['total_games_played_2023'] = $gamesBySeasonById[$id][2023].Count
            $out['total_games_played_2024'] = $gamesBySeasonById[$id][2024].Count
            $out['total_games_played_2025'] = $gamesBySeasonById[$id][2025].Count
        } elseif ($property.Name -in @('total_games_played_2023','total_games_played_2024','total_games_played_2025')) {
            continue
        } else {
            $out[$property.Name] = $property.Value
        }
    }
    $updated.Add([pscustomobject]$out)
}

$updated | Export-Csv -LiteralPath $tempPath -NoTypeInformation
Move-Item -LiteralPath $tempPath -Destination $sourcePath -Force

Write-Output "Updated: $sourcePath"
Write-Output "Backup: $backupPath"
Write-Output "Rows: $($updated.Count)"
Write-Output "Regular/post-season games indexed: $($seasonByGameId.Count)"
Write-Output "Matched receiver play rows: $matchedRows of $playRows"
foreach ($season in 2023,2024,2025) {
    $propertyName = "total_games_played_$season"
    $counts = @($updated | ForEach-Object { [int]$_.$propertyName })
    Write-Output "$season players with at least one game: $(@($counts | Where-Object { $_ -gt 0 }).Count); total player-game counts: $(($counts | Measure-Object -Sum).Sum)"
}
