$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$sourcePath = Join-Path $root 'Player_Stats_Success_Defense_2023-25.csv'
$playersPath = Join-Path $root 'players.csv'
$careerPath = Join-Path $root 'player_career_successes.csv'
$playsPath = Join-Path $root 'player_play.csv'
$backupPath = Join-Path $root 'Player_Stats_Success_Defense_2023-25_preOverallSuccess_backup.csv'
$tempPath = Join-Path $root 'Player_Stats_Success_Defense_2023-25.overall_success.tmp.csv'

function Get-NullableDouble($value) {
    if ($null -eq $value -or [string]::IsNullOrWhiteSpace([string]$value) -or [string]$value -eq 'NA') { return $null }
    return [double]$value
}

function Get-SeasonFromGameId([string]$gameId) {
    if ([string]::IsNullOrWhiteSpace($gameId) -or $gameId.Length -lt 6) { return $null }
    $prefix = Get-NullableDouble $gameId.Substring(0, 6)
    if ($null -eq $prefix) { return $null }
    if ($prefix -ge 202307 -and $prefix -le 202402) { return 2023 }
    if ($prefix -ge 202407 -and $prefix -le 202502) { return 2024 }
    if ($prefix -ge 202507 -and $prefix -le 202602) { return 2025 }
    return $null
}

function Is-Yes([string]$value) {
    return $value -match '^(yes|true|1)$'
}

$source = @(Import-Csv -LiteralPath $sourcePath)
$players = @(Import-Csv -LiteralPath $playersPath)
$careerRows = @(Import-Csv -LiteralPath $careerPath)
$playerById = @{}
foreach ($p in $players) { $playerById[[string]$p.nfl_id] = $p }
$careerById = @{}
foreach ($c in $careerRows) { $careerById[[string]$c.nfl_id] = $c }

$undraftedIds = @{}
foreach ($row in $source) {
    $p = $playerById[[string]$row.nfl_id]
    $round = if ($null -ne $p) { [string]$p.draft_round } else { '' }
    if ([string]::IsNullOrWhiteSpace($round) -or $round -eq 'NA') { $undraftedIds[[string]$row.nfl_id] = $true }
}

$firstSeasonById = @{}
if ($undraftedIds.Count -gt 0) {
    foreach ($play in (Import-Csv -LiteralPath $playsPath)) {
        $id = [string]$play.nfl_id
        if (-not $undraftedIds.ContainsKey($id)) { continue }
        $season = Get-SeasonFromGameId ([string]$play.game_id)
        if ($null -eq $season) { continue }
        if (-not $firstSeasonById.ContainsKey($id) -or $season -lt [int]$firstSeasonById[$id]) { $firstSeasonById[$id] = $season }
    }
}

if (-not (Test-Path -LiteralPath $backupPath)) { Copy-Item -LiteralPath $sourcePath -Destination $backupPath }

$updated = [System.Collections.Generic.List[object]]::new()
$criterionCounts = @{ Award = 0; GamesStarted = 0; Yearly = 0; OverallYes = 0; OverallNo = 0; Undrafted = 0; MissingEntry = 0 }

foreach ($row in $source) {
    $id = [string]$row.nfl_id
    $p = $playerById[$id]
    $c = $careerById[$id]
    $round = if ($null -ne $p) { [string]$p.draft_round } else { '' }
    $undrafted = [string]::IsNullOrWhiteSpace($round) -or $round -eq 'NA'
    if ($undrafted) { $criterionCounts.Undrafted++ }

    $entrySeason = $null
    if ($undrafted) {
        if ($firstSeasonById.ContainsKey($id)) { $entrySeason = [int]$firstSeasonById[$id] }
    } else {
        $entrySeason = Get-NullableDouble $row.draft_year
        if ($null -ne $entrySeason) { $entrySeason = [int]$entrySeason }
    }

    $award = (Get-NullableDouble $row.post_season_award)
    $awardYes = $null -ne $award -and $award -ge 1
    if ($awardYes) { $criterionCounts.Award++ }

    $teamGames = $null
    if ($null -ne $entrySeason -and $entrySeason -ge 2023 -and $entrySeason -le 2025) {
        if ($undrafted) { $teamGames = 17 * (2025 - $entrySeason + 1) }
        else { $teamGames = @{ 2023 = 51; 2024 = 34; 2025 = 17 }[$entrySeason] }
    } else { $criterionCounts.MissingEntry++ }

    $careerStarted = if ($null -ne $c) { Get-NullableDouble $c.career_games_started } else { $null }
    $gamesStartedYes = $null -ne $teamGames -and $null -ne $careerStarted -and $careerStarted -gt (0.60 * $teamGames)
    if ($gamesStartedYes) { $criterionCounts.GamesStarted++ }

    $eligibleSeasons = @()
    if ($null -ne $entrySeason) { $eligibleSeasons = @(@(2023, 2024, 2025) | Where-Object { $_ -ge $entrySeason }) }
    $yearlyYesCount = 0
    foreach ($season in $eligibleSeasons) {
        if (Is-Yes ([string]$row."${season}_success")) { $yearlyYesCount++ }
    }
    $yearlyYes = switch ($eligibleSeasons.Count) {
        3 { $yearlyYesCount -ge 2 }
        2 { $yearlyYesCount -ge 1 }
        1 { $yearlyYesCount -ge 1 }
        default { $false }
    }
    if ($yearlyYes) { $criterionCounts.Yearly++ }

    $reasons = [System.Collections.Generic.List[string]]::new()
    if ($awardYes) { $reasons.Add('Post Season Award') }
    if ($gamesStartedYes) { $reasons.Add('Career Games Started %') }
    if ($yearlyYes) { $reasons.Add('Season Success Factor') }
    $overall = if ($reasons.Count -gt 0) { 'Yes' } else { 'No' }
    $reasonText = if ($reasons.Count -gt 0) { $reasons -join '; ' } else { 'None' }
    if ($overall -eq 'Yes') { $criterionCounts.OverallYes++ } else { $criterionCounts.OverallNo++ }

    $out = [ordered]@{}
    foreach ($property in $row.PSObject.Properties) {
        if ($property.Name -eq 'overall_success') {
            $out[$property.Name] = $overall
            $out['overall_success_reason'] = $reasonText
        } elseif ($property.Name -eq 'overall_success_reason') {
            continue
        }
        else { $out[$property.Name] = $property.Value }
    }
    $updated.Add([pscustomobject]$out)
}

$updated | Export-Csv -LiteralPath $tempPath -NoTypeInformation
Move-Item -LiteralPath $tempPath -Destination $sourcePath -Force

Write-Output "Updated: $sourcePath"
Write-Output "Backup: $backupPath"
Write-Output "Rows: $($updated.Count)"
Write-Output "Undrafted: $($criterionCounts.Undrafted)"
Write-Output "MissingEntrySeason: $($criterionCounts.MissingEntry)"
Write-Output "AwardYes: $($criterionCounts.Award)"
Write-Output "GamesStartedYes: $($criterionCounts.GamesStarted)"
Write-Output "YearlyRuleYes: $($criterionCounts.Yearly)"
Write-Output "OverallYes: $($criterionCounts.OverallYes)"
Write-Output "OverallNo: $($criterionCounts.OverallNo)"
