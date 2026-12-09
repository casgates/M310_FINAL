$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$season = 2023
$tag = '2023'
$minGames = 5
$threshold = 50.0
$rareEventFloor = 1.0
$version = 'SSF-REC-v1.0'
$weights = @{
    WR = @{ Receptions = 35.0; RecYards = 45.0; TD = 20.0 }
    TE = @{ Receptions = 40.0; RecYards = 40.0; TD = 20.0 }
}
$k = @{ Receptions = 3.0; RecYards = 3.0; TD = 8.0 }

function Get-NullableDouble($value) {
    if ($null -eq $value -or [string]::IsNullOrWhiteSpace([string]$value) -or [string]$value -eq 'NA') { return $null }
    return [double]::Parse([string]$value, [Globalization.CultureInfo]::InvariantCulture)
}

function Get-CategoryPoints([double]$index, [string]$category, [double]$total) {
    if ($index -lt 0.50) { $points = 0 }
    elseif ($index -lt 0.80) { $points = 1 }
    elseif ($index -lt 1.20) { $points = 2 }
    elseif ($index -lt 1.50) { $points = 3 }
    else { $points = 4 }
    if ($category -eq 'TD' -and $total -eq 0 -and $points -gt 2) { $points = 2 }
    return [int]$points
}

$source = @(Import-Csv -LiteralPath (Join-Path $root 'Player_Stats_Success_Receiving_2023-25.csv'))
$playersById = @{}
$statsById = @{}
foreach ($row in $source) {
    $id = [string]$row.nfl_id
    $playersById[$id] = $row
    $statsById[$id] = @{
        Games = [System.Collections.Generic.HashSet[string]]::new()
        Receptions = 0.0
        RecYards = 0.0
        TD = 0.0
    }
}

$validGameIds = [System.Collections.Generic.HashSet[string]]::new()
foreach ($game in (Import-Csv -LiteralPath (Join-Path $root 'games.csv'))) {
    if ([int]$game.season -eq $season -and [string]$game.season_type -match '(?i)^REG$') {
        [void]$validGameIds.Add([string]$game.game_id)
    }
}

$playRows = 0
$matchedPlayRows = 0
foreach ($play in (Import-Csv -LiteralPath (Join-Path $root 'player_play.csv'))) {
    $playRows++
    $id = [string]$play.nfl_id
    $gameId = [string]$play.game_id
    if (-not $playersById.ContainsKey($id) -or -not $validGameIds.Contains($gameId)) { continue }
    $matchedPlayRows++
    $stats = $statsById[$id]
    [void]$stats.Games.Add($gameId)
    if ([string]$play.play_nullified_by_penalty -ne 'N') { continue }
    $recYards = Get-NullableDouble $play.rec_yards
    if ($null -ne $recYards) {
        $stats.Receptions++
        $stats.RecYards += $recYards
        if ([string]$play.play_description -match '(?i)touchdown' -and [string]$play.play_description -notmatch '(?i)nullified|no play|reversed') {
            $stats.TD++
        }
    }
}

$benchmark = @(Import-Csv -LiteralPath (Join-Path $root 'PFR_NFL_Average_Receiving_Stats.csv'))[0]
$avgGames = Get-NullableDouble $benchmark.Avg_GamesPlayed_2023
$avgRec = Get-NullableDouble $benchmark.Avg_Receptions_2023
$avgYds = Get-NullableDouble $benchmark.Avg_Receiving_Yards_2023
$avgTD = Get-NullableDouble $benchmark.Avg_Touchdowns_2023
$benchRates = @{
    Receptions = if ($avgGames -gt 0) { $avgRec / $avgGames } else { $null }
    RecYards = if ($avgGames -gt 0) { $avgYds / $avgGames } else { $null }
    TD = if ($avgGames -gt 0) { $avgTD / $avgGames } else { $null }
}
$benchmarkValid = $null -ne $avgGames -and $avgGames -gt 0 -and $null -ne $avgRec -and $null -ne $avgYds -and $null -ne $avgTD -and $benchRates.Values -notcontains $null

$audit = [System.Collections.Generic.List[object]]::new()
foreach ($row in $source) {
    $id = [string]$row.nfl_id
    $position = [string]$row.nfl_position
    $draftYear = Get-NullableDouble $row.draft_year
    $stats = $statsById[$id]
    $games = [double]$stats.Games.Count
    $receptions = [double]$stats.Receptions
    $recYards = [double]$stats.RecYards
    $td = [double]$stats.TD
    $flags = [System.Collections.Generic.List[string]]::new()
    $status = $null
    $methodology = $null
    $success = $null
    $score = $null
    $contributions = @{ Receptions = $null; RecYards = $null; TD = $null }
    $points = @{ Receptions = $null; RecYards = $null; TD = $null }
    $indices = @{ Receptions = $null; RecYards = $null; TD = $null }

    if ($position -notin @('WR','TE')) {
        $flags.Add('UnmappedPosition')
        $status = 'Insufficient Data'
    } elseif ($null -eq $draftYear) {
        $flags.Add('MissingDraftYear')
        $status = 'Insufficient Data'
    } elseif ($season -lt $draftYear) {
        $flags.Add('PreDraft')
        $status = 'Not Applicable'
    } elseif ($games -eq 0) {
        $flags.Add('NoParticipation')
        $status = 'Did Not Participate'
        $success = 'No'
    } elseif ($games -lt $minGames) {
        $flags.Add('InsufficientParticipation')
        $status = 'Insufficient Participation'
        $success = 'No'
    } elseif (-not $benchmarkValid) {
        $flags.Add('MissingBenchmark')
        $status = 'Insufficient Benchmark Data'
    } else {
        if ($games -gt 17) { $flags.Add('GamesOver17Review') }
        if ($receptions -lt 0 -or $receptions -ne [math]::Floor($receptions)) { $flags.Add('InvalidReceptions') }
        if ($td -lt 0 -or $td -ne [math]::Floor($td)) { $flags.Add('InvalidTouchdowns') }
        if ($td -gt $receptions) { $flags.Add('TouchdownsExceedReceptions') }
        if ($receptions -eq 0 -and $recYards -ne 0) { $flags.Add('ZeroReceptionsNonzeroYards') }
        $flags.Add('PooledWRTEBenchmark')
        foreach ($category in @('Receptions','RecYards','TD')) {
            $x = @{ Receptions = $receptions; RecYards = $recYards; TD = $td }[$category]
            $b = $benchRates[$category]
            if ($category -eq 'TD') {
                $index = 1.0 + (($x - ($games * $b)) / [math]::Max((($games + $k[$category]) * $b), $rareEventFloor))
            } elseif ($b -gt 0) {
                $index = ($x + ($k[$category] * $b)) / (($games + $k[$category]) * $b)
            } else {
                $flags.Add("ZeroBenchmark_$category")
                $index = 1.0
            }
            $indices[$category] = $index
            $points[$category] = Get-CategoryPoints -index $index -category $category -total $x
            $contributions[$category] = ($points[$category] / 4.0) * $weights[$position][$category]
        }
        if ($flags | Where-Object { $_ -match '^Invalid|Exceed|ZeroReceptions' }) {
            $status = 'Insufficient Data'
        } else {
            $score = ($contributions.Values | Measure-Object -Sum).Sum
            $success = if ($score -ge $threshold) { 'Yes' } else { 'No' }
            $status = if ($success -eq 'Yes') { 'Successful' } else { 'Below Benchmark' }
            $methodology = 'Games Adjusted'
        }
    }

    $out = [ordered]@{
        nfl_id = $id
        display_name = $row.display_name
        nfl_position = $position
        draft_year = $row.draft_year
        season = $season
        games_played = $games
        participation_fraction = $games / 17.0
        receptions = $receptions
        receiving_yards = $recYards
        receiving_touchdowns = $td
        benchmark_population = 'PFR WR/TE pooled receivers'
        benchmark_source = 'PFR_NFL_Average_Receiving_Stats.csv'
        benchmark_avg_games = $avgGames
        benchmark_avg_receptions = $avgRec
        benchmark_avg_receiving_yards = $avgYds
        benchmark_avg_touchdowns = $avgTD
        benchmark_rate_receptions = $benchRates.Receptions
        benchmark_rate_receiving_yards = $benchRates.RecYards
        benchmark_rate_touchdowns = $benchRates.TD
        K_receptions = $k.Receptions
        K_receiving_yards = $k.RecYards
        K_touchdowns = $k.TD
        PI_receptions = $indices.Receptions
        PI_receiving_yards = $indices.RecYards
        PI_touchdowns = $indices.TD
        points_receptions = $points.Receptions
        points_receiving_yards = $points.RecYards
        points_touchdowns = $points.TD
        weight_receptions = $weights[$position].Receptions
        weight_receiving_yards = $weights[$position].RecYards
        weight_touchdowns = $weights[$position].TD
        SSF_Receptions_Score_2023 = $contributions.Receptions
        SSF_RecYards_Score_2023 = $contributions.RecYards
        SSF_TD_Score_2023 = $contributions.TD
        SSF_Overall_Score_2023 = $score
        SSF_2023_Success = $success
        SSF_2023_EvaluationStatus = $status
        SSF_2023_EvaluationMethodology = $methodology
        SSF_AlgorithmVersion = $version
        SSF_DataQualityFlags = if ($flags.Count) { $flags -join ';' } else { 'None' }
    }
    $audit.Add([pscustomobject]$out)
}

$previewPath = Join-Path $root 'Player_Stats_Success_Receiving_2023_SSF_preview.csv'
$summaryPath = Join-Path $root 'Player_Stats_Success_Receiving_2023_SSF_summary.csv'
$audit | Export-Csv -LiteralPath $previewPath -NoTypeInformation
$summary = foreach ($position in @('WR','TE')) {
    foreach ($statusValue in @('Successful','Below Benchmark','Did Not Participate','Insufficient Participation','Not Applicable','Insufficient Data')) {
        $subset = @($audit | Where-Object { $_.nfl_position -eq $position -and $_.SSF_2023_EvaluationStatus -eq $statusValue })
        if ($subset.Count -gt 0) {
            $scores = @($subset | Where-Object { $null -ne $_.SSF_Overall_Score_2023 } | ForEach-Object { [double]$_.SSF_Overall_Score_2023 })
            [pscustomobject]@{
                Season = $season
                Position = $position
                EvaluationStatus = $statusValue
                Records = $subset.Count
                MeanScore = if ($scores.Count) { ($scores | Measure-Object -Average).Average } else { $null }
                Successful = @($subset | Where-Object { $_.SSF_2023_Success -eq 'Yes' }).Count
                No = @($subset | Where-Object { $_.SSF_2023_Success -eq 'No' }).Count
            }
        }
    }
}
$summary | Export-Csv -LiteralPath $summaryPath -NoTypeInformation
Write-Output "Preview: $previewPath"
Write-Output "Summary: $summaryPath"
Write-Output "Rows: $($audit.Count)"
Write-Output "Evaluated: $(@($audit | Where-Object { $_.SSF_2023_EvaluationStatus -in @('Successful','Below Benchmark') }).Count)"
Write-Output "SuccessYes: $(@($audit | Where-Object { $_.SSF_2023_Success -eq 'Yes' }).Count)"
Write-Output "SuccessNo: $(@($audit | Where-Object { $_.SSF_2023_Success -eq 'No' }).Count)"
Write-Output "Regular-season player-play rows matched: $matchedPlayRows of $playRows"
