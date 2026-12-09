$ErrorActionPreference = 'Stop'

$season = if ($args.Count -gt 0) { [int]$args[0] } else { 2023 }
$tag = [string]$season
$minGames = [math]::Ceiling(17 * 0.25)
$successThreshold = 50.0
$rareEventDenominatorFloor = 1.0
$k = @{ Int = 8.0; FR = 10.0; Tackles = 3.0; Sacks = 5.0 }

$weights = @{
    'Defensive Line' = @{ Int = 5.0; FR = 5.0; Tackles = 40.0; Sacks = 50.0 }
    'Linebackers' = @{ Int = 15.0; FR = 5.0; Tackles = 55.0; Sacks = 25.0 }
    'Defensive Backs' = @{ Int = 40.0; FR = 5.0; Tackles = 50.0; Sacks = 5.0 }
}

function Get-PositionGroup([string]$position) {
    if ([string]::IsNullOrWhiteSpace($position)) { return $null }
    if ($position -match '^(DE|LDE|RDE)(/|$)' -or $position -match '^(DT|LDT|RDT|NT)(/|$)') { return 'Defensive Line' }
    if ($position -match 'LB') { return 'Linebackers' }
    if ($position -eq 'S' -or $position -eq 'DB' -or $position -match '(^|/)(CB|LCB|RCB|FS|SS)($|/)') { return 'Defensive Backs' }
    return $null
}

function Get-NullableDouble($value) {
    if ($null -eq $value -or [string]::IsNullOrWhiteSpace([string]$value)) { return $null }
    return [double]$value
}

function Get-CategoryPoints([double]$index, [bool]$rareEvent, [double]$statTotal) {
    if ($index -lt 0.50) { $points = 0 }
    elseif ($index -lt 0.80) { $points = 1 }
    elseif ($index -lt 1.20) { $points = 2 }
    elseif ($index -lt 1.50) { $points = 3 }
    else { $points = 4 }
    if ($rareEvent -and $statTotal -eq 0 -and $points -gt 2) { $points = 2 }
    return [int]$points
}

$players = Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'Player_Stats_Success_Defense_2023-25.csv')
$benchRows = Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'NFL_Defensive_Stats.csv')
$benchmarks = @{}
foreach ($b in $benchRows) {
    $benchmarks[$b.'Defensive Category'] = [pscustomobject]@{
        AvgGames = [double]$b.PSObject.Properties["Avg_GamesPlayed_$tag"].Value
        Int = [double]$b.PSObject.Properties["Avg_Int_$tag"].Value
        FR = [double]$b.PSObject.Properties["Avg_FR_$tag"].Value
        Sacks = [double]$b.PSObject.Properties["Avg_Sacks_$tag"].Value
        Tackles = [double]$b.PSObject.Properties["Avg_Tackles_$tag"].Value
    }
}

$audit = [System.Collections.Generic.List[object]]::new()
foreach ($player in $players) {
    $group = Get-PositionGroup $player.nfl_position
    $draftYear = Get-NullableDouble $player.draft_year
    $games = Get-NullableDouble $player."total_games_played_$tag"
    $flags = [System.Collections.Generic.List[string]]::new()
    $status = $null
    $methodology = $null
    $success = $null
    $score = $null
    $participation = if ($null -ne $games) { $games / 17.0 } else { $null }
    $benchmarkGames = $null
    $benchmarkRates = @{}
    $indices = @{}
    $points = @{}
    $contributions = @{}

    if ($null -eq $group -or -not $benchmarks.ContainsKey($group)) {
        $flags.Add('UnmappedPosition')
        $status = 'Insufficient Benchmark Data'
    } elseif ($null -ne $draftYear -and $season -lt $draftYear) {
        $flags.Add('PreDraft')
        $status = 'Not Applicable'
    } elseif ($null -eq $games) {
        $flags.Add('MissingGamesPlayed')
        $status = 'Insufficient Data'
    } elseif ($games -eq 0) {
        $flags.Add('NoParticipation')
        $status = 'Did Not Participate'
        $success = 'No'
    } elseif ($games -lt $minGames) {
        $flags.Add('InsufficientParticipation')
        $status = 'Insufficient Participation'
        $success = 'No'
    } else {
        $benchmark = $benchmarks[$group]
        $benchmarkGames = $benchmark.AvgGames
        if ($benchmarkGames -le 0) {
            $flags.Add('ZeroBenchmarkGames')
            $status = 'Insufficient Benchmark Data'
        } else {
            foreach ($category in @('Int','FR','Tackles','Sacks')) {
                $statColumn = switch ($category) {
                    'Int' { "total_interceptions_$tag" }
                    'FR' { "total_recovered_fumbles_$tag" }
                    'Tackles' { "total_tackles_$tag" }
                    'Sacks' { "total_sacks_$tag" }
                }
                $x = Get-NullableDouble $player.$statColumn
                $avgSeason = Get-NullableDouble $benchmark.$category
                if ($null -eq $x) { $flags.Add("MissingPlayerStatistic_$category"); continue }
                if ($null -eq $avgSeason) { $flags.Add("MissingBenchmark_$category"); continue }
                $bRate = $avgSeason / $benchmarkGames
                $benchmarkRates[$category] = $bRate
                if (($category -in @('Tackles','Sacks')) -and $bRate -gt 0) {
                    $index = ($x + ($k[$category] * $bRate)) / (($games + $k[$category]) * $bRate)
                } else {
                    if (($category -in @('Tackles','Sacks')) -and $bRate -eq 0) { $flags.Add("ZeroBenchmark_$category") }
                    $denominator = [math]::Max((($games + $k[$category]) * $bRate), $rareEventDenominatorFloor)
                    $index = 1.0 + (($x - ($games * $bRate)) / $denominator)
                }
                $indices[$category] = $index
                $categoryPoints = Get-CategoryPoints -index $index -rareEvent ($category -in @('Int','FR')) -statTotal $x
                $points[$category] = $categoryPoints
                $contributions[$category] = ($categoryPoints / 4.0) * $weights[$group][$category]
            }
            if ($flags.Count -eq 0) {
                $score = ($contributions.Values | Measure-Object -Sum).Sum
                $success = if ($score -ge $successThreshold) { 'Yes' } else { 'No' }
                $status = 'Evaluated'
                $methodology = 'Games Adjusted'
            } else {
                $status = 'Insufficient Data'
            }
        }
    }

    $out = [ordered]@{}
    foreach ($property in $player.PSObject.Properties) { $out[$property.Name] = $property.Value }
    $out["SSF_${tag}_PositionGroup"] = $group
    $out["SSF_${tag}_GamesPlayed"] = $games
    $out["SSF_${tag}_ParticipationPct"] = $participation
    $out["SSF_${tag}_NFLAvgGamesPlayed"] = $benchmarkGames
    $out["SSF_${tag}_BenchmarkRate_Int"] = $benchmarkRates['Int']
    $out["SSF_${tag}_BenchmarkRate_FR"] = $benchmarkRates['FR']
    $out["SSF_${tag}_BenchmarkRate_Tackles"] = $benchmarkRates['Tackles']
    $out["SSF_${tag}_BenchmarkRate_Sacks"] = $benchmarkRates['Sacks']
    $out["SSF_${tag}_K_Int"] = $k.Int
    $out["SSF_${tag}_K_FR"] = $k.FR
    $out["SSF_${tag}_K_Tackles"] = $k.Tackles
    $out["SSF_${tag}_K_Sacks"] = $k.Sacks
    $out["SSF_${tag}_Index_Int"] = $indices['Int']
    $out["SSF_${tag}_Index_FR"] = $indices['FR']
    $out["SSF_${tag}_Index_Tackles"] = $indices['Tackles']
    $out["SSF_${tag}_Index_Sacks"] = $indices['Sacks']
    $out["SSF_${tag}_Points_Int"] = $points['Int']
    $out["SSF_${tag}_Points_FR"] = $points['FR']
    $out["SSF_${tag}_Points_Tackles"] = $points['Tackles']
    $out["SSF_${tag}_Points_Sacks"] = $points['Sacks']
    $out["SSF_${tag}_Weight_Int"] = if ($group) { $weights[$group].Int } else { $null }
    $out["SSF_${tag}_Weight_FR"] = if ($group) { $weights[$group].FR } else { $null }
    $out["SSF_${tag}_Weight_Tackles"] = if ($group) { $weights[$group].Tackles } else { $null }
    $out["SSF_${tag}_Weight_Sacks"] = if ($group) { $weights[$group].Sacks } else { $null }
    $out["SSF_${tag}_Contribution_Int"] = $contributions['Int']
    $out["SSF_${tag}_Contribution_FR"] = $contributions['FR']
    $out["SSF_${tag}_Contribution_Tackles"] = $contributions['Tackles']
    $out["SSF_${tag}_Contribution_Sacks"] = $contributions['Sacks']
    $out["SSF_${tag}_SuccessScore"] = $score
    $out["SSF_${tag}_Success"] = $success
    $out["SSF_${tag}_EvaluationStatus"] = $status
    $out["SSF_${tag}_Methodology"] = $methodology
    $out["SSF_${tag}_DataQualityFlags"] = if ($flags.Count) { $flags -join ';' } else { 'None' }
    $out['SSF_AlgorithmVersion'] = 'SSF Version 1.0 - Games Adjusted'
    $audit.Add([pscustomobject]$out)
}

$previewPath = Join-Path $PSScriptRoot "Player_Stats_Success_Defense_${tag}_SSF_preview.csv"
$summaryPath = Join-Path $PSScriptRoot "Player_Stats_Success_Defense_${tag}_SSF_summary.csv"
$audit | Export-Csv -LiteralPath $previewPath -NoTypeInformation

$summary = [System.Collections.Generic.List[object]]::new()
foreach ($g in @('Defensive Line','Linebackers','Defensive Backs')) {
    foreach ($status in @('Evaluated','Not Applicable','Did Not Participate','Insufficient Participation','Insufficient Data','Insufficient Benchmark Data')) {
        $subset = @($audit | Where-Object { $_."SSF_${tag}_PositionGroup" -eq $g -and $_."SSF_${tag}_EvaluationStatus" -eq $status })
        if ($subset.Count -eq 0) { continue }
        $evaluatedScores = @($subset | Where-Object { $null -ne $_."SSF_${tag}_SuccessScore" } | ForEach-Object { [double]$_["SSF_${tag}_SuccessScore"] })
        $summary.Add([pscustomobject]@{
            Season = $season
            DefensiveCategory = $g
            EvaluationStatus = $status
            PlayerCount = $subset.Count
            SuccessYes = @($subset | Where-Object { $_."SSF_${tag}_Success" -eq 'Yes' }).Count
            SuccessNo = @($subset | Where-Object { $_."SSF_${tag}_Success" -eq 'No' }).Count
            AverageSuccessScore = if ($evaluatedScores.Count) { ($evaluatedScores | Measure-Object -Average).Average } else { $null }
        })
    }
}
$summary | Export-Csv -LiteralPath $summaryPath -NoTypeInformation

Write-Output "Preview: $previewPath"
Write-Output "Summary: $summaryPath"
Write-Output "Rows: $($audit.Count)"
Write-Output "Evaluated: $(@($audit | Where-Object { $_."SSF_${tag}_EvaluationStatus" -eq 'Evaluated' }).Count)"
Write-Output "SuccessYes: $(@($audit | Where-Object { $_."SSF_${tag}_Success" -eq 'Yes' }).Count)"
Write-Output "SuccessNo: $(@($audit | Where-Object { $_."SSF_${tag}_Success" -eq 'No' }).Count)"
