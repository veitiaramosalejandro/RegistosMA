. (Join-Path $PSScriptRoot 'Quality_Causality.ps1')
# Analyzer-only scalar observations. No changes to the visual quality segments or source events.
function Get-PlaybackInterpolationSeries {
    param($Entries,$Items,[double]$Duration)
    foreach($cache in @($script:PlaybackInterpolationCaches)){
        if($cache -and [object]::ReferenceEquals($cache.Entries,$Entries) -and [object]::ReferenceEquals($cache.Items,$Items) -and $cache.Duration -eq $Duration){return $cache.Series}
    }
    $q=@{};$s=@{};$f=@{}
    foreach($e in @((Get-PlaybackContextOccurrences $Items)|Sort-Object timestamp_seconds,created_at_utc,id)){
        $at=[double]$e.timestamp_seconds;if($at -lt 0 -or $at -gt $Duration){continue}
        switch([string]$e.occurrence){
            'QualityClassificationChanged' {$q[$at]=[double](Convert-RecordingQualityValue $e.value)}
            'SpindleAdjusted' {$s[$at]=Get-PlaybackAdjustmentPercent $e.value}
            'FeedAdjusted' {$f[$at]=Get-PlaybackAdjustmentPercent $e.value}
            'ContextChanged' {foreach($p in $e.value.PSObject.Properties){if($p.Name -eq 'SpindleOverridePercent'){$s[$at]=$p.Value};if($p.Name -eq 'FeedOverridePercent'){$f[$at]=$p.Value}}}
        }
    }
    $initial=Get-PlaybackInitialValues $Entries $Items
    if($null -ne $initial.Spindle -and -not $s.ContainsKey([double]0)){$s[[double]0]=$initial.Spindle}
    if($null -ne $initial.Feed -and -not $f.ContainsKey([double]0)){$f[[double]0]=$initial.Feed}
    if(-not $q.Count){$q[0.0]=0.0}
    if(-not $s.Count){$s[0.0]=$initial.Spindle}
    if(-not $f.Count){$f[0.0]=$initial.Feed}
    $series=@{}
    foreach($spec in @(@('Quality',$q),@('Spindle',$s),@('Feed',$f))){
        $series[$spec[0]]=@(foreach($key in @($spec[1].Keys|Sort-Object)){
            $v=$spec[1][$key];if($null -ne $v){$v=[Math]::Round([double]$v,1,[MidpointRounding]::AwayFromZero)}
            [pscustomobject]@{Time=[double]$key;Value=$v}
        })
    }
    $series.Quality=@(Get-RecordingQualityCurve $Items $Duration $initial.Quality)
    $series.Assessments=@($Items|Where-Object {([double]$_.timestamp_seconds -ge 0 -and [double]$_.timestamp_seconds -le $Duration) -and ($_.occurrence -eq 'QualityClassificationChanged' -or (-not $_.occurrence -and $_.event_changes.quality))}|Sort-Object timestamp_seconds,created_at_utc,id)
    if(-not $series.Quality.Count){$series.Quality=@([pscustomobject]@{Time=0.0;Value=0.0;Step=$false})}
    $script:PlaybackInterpolationCaches=@(@($script:PlaybackInterpolationCaches|Select-Object -Last 3)+@{Entries=$Entries;Items=$Items;Duration=$Duration;Series=$series})
    return $series
}

<#
.SYNOPSIS
Reads explicit initial scalar values without replaying the original execution-start snapshot over edits.
#>
function Get-PlaybackInitialValues {
    param($Entries,$Items)
    $first=@($Entries|Sort-Object timestamp_seconds|Select-Object -First 1)
    $context=if($first.Count){$first[0].context}else{$null}
    $spindle=$context.Parameters.SpindleSpeed.AdjustmentPercent;$feed=$context.Parameters.FeedRate.AdjustmentPercent
    if($null -ne $context.SpindleOverridePercent){$spindle=$context.SpindleOverridePercent}
    if($null -ne $context.FeedOverridePercent){$feed=$context.FeedOverridePercent}
    foreach($revision in @($Items|Where-Object occurrence -eq 'InitialContextProvided'|Sort-Object created_at_utc,timestamp_seconds,id)){
        if($null -ne $revision.value.spindleOverridePercent){$spindle=$revision.value.spindleOverridePercent}
        if($null -ne $revision.value.feedOverridePercent){$feed=$revision.value.feedOverridePercent}
    }
    return [pscustomobject]@{Quality=(Convert-RecordingQualityValue $context.QualityClassification);Spindle=$spindle;Feed=$feed}
}
function Get-PlaybackAdjustmentPercent {
    param($Value)
    if($Value -is [Collections.IDictionary]){return $Value['AdjustmentPercent']}
    if($null -ne $Value -and $Value.PSObject.Properties['AdjustmentPercent']){return $Value.AdjustmentPercent}
    if($Value -is [pscustomobject]){return $null}
    return $Value
}
function Get-PlaybackInterpolatedValue {
    param($Points,[double]$Seconds,[switch]$Quality)
    if(-not $Points.Count){return $null}
    if($Seconds -lt $Points[0].Time){return $Points[0].Value}
    for($i=0;$i -lt $Points.Count-1;$i++){
        $a=$Points[$i];$b=$Points[$i+1];if($Seconds -ge $b.Time){continue}
        if(($b.PSObject.Properties['Step'] -and $b.Step) -or $null -eq $a.Value -or $null -eq $b.Value -or ($Quality -and ($a.Value -eq 0 -or $b.Value -eq 0))){return $a.Value}
        $steps=[int][Math]::Round([Math]::Abs($b.Value-$a.Value)*10)
        if(-not $steps){return $a.Value}
        $done=[Math]::Max(0,[Math]::Min($steps,[Math]::Floor(($Seconds-$a.Time)/($b.Time-$a.Time)*$steps+1e-8)))
        return [Math]::Round(($a.Value+[Math]::Sign($b.Value-$a.Value)*$done/10.0),1,[MidpointRounding]::AwayFromZero)
    }
    return $Points[-1].Value
}
function Get-PlaybackInterpolatedValues {
    param($Series,[double]$Seconds)
    return [pscustomobject]@{Quality=(Get-PlaybackInterpolatedValue $Series.Quality $Seconds -Quality);Spindle=(Get-PlaybackInterpolatedValue $Series.Spindle $Seconds);Feed=(Get-PlaybackInterpolatedValue $Series.Feed $Seconds)}
}
function Get-PlaybackInterpolationPositions {
    param($Series,[double]$From,[double]$To)
    foreach($name in @('Quality','Spindle','Feed')){
        $points=$Series[$name]
        foreach($p in $points){if($p.Time -gt $From -and $p.Time -le $To){[double]$p.Time}}
        for($i=0;$i -lt $points.Count-1;$i++){
            $a=$points[$i];$b=$points[$i+1]
            if(($b.PSObject.Properties['Step'] -and $b.Step) -or $null -eq $a.Value -or $null -eq $b.Value -or ($name -eq 'Quality' -and ($a.Value -eq 0 -or $b.Value -eq 0))){continue}
            $n=[int][Math]::Round([Math]::Abs($b.Value-$a.Value)*10)
            if(-not $n -or $b.Time -le $From -or $a.Time -ge $To){continue}
            $first=[Math]::Max(1,[Math]::Floor(($From-$a.Time)/($b.Time-$a.Time)*$n)+1)
            $last=[Math]::Min($n,[Math]::Floor(($To-$a.Time)/($b.Time-$a.Time)*$n+1e-8))
            for($j=$first;$j -le $last;$j++){$at=$a.Time+($b.Time-$a.Time)*$j/$n;if($at -gt $From -and $at -le $To){$at}}
        }
    }
}
<#
.SYNOPSIS
Identifies a varying gradual interval for tooltip labeling without changing its sampled value.
#>
function Test-PlaybackTooltipEstimated {
    param($Points,[double]$Seconds,[switch]$Quality)
    for($i=0;$i -lt $Points.Count-1;$i++){
        $a=$Points[$i];$b=$Points[$i+1]
        if($Seconds -lt $a.Time -or $Seconds -ge $b.Time){continue}
        return (-not ($b.PSObject.Properties['Step'] -and $b.Step) -and $null -ne $a.Value -and $null -ne $b.Value -and $a.Value -ne $b.Value -and -not ($Quality -and ($a.Value -eq 0 -or $b.Value -eq 0)))
    }
    return $false
}

function Get-PlaybackNumericTooltip {
    param($Entries,$Items,[double]$Duration,[double]$Seconds)
    $series=Get-PlaybackInterpolationSeries $Entries $Items $Duration
    $qualityLabel=if(Test-PlaybackTooltipEstimated $series.Quality $Seconds -Quality){Get-QualityText 'Estimated quality: ' 'Qualidade estimada: '}else{Get-QualityText 'Quality classification: ' 'Classificação de qualidade: '}
    $spindleLabel=if(Test-PlaybackTooltipEstimated $series.Spindle $Seconds){Get-QualityText 'Estimated spindle adjustment: ' 'Ajuste de rotação estimado: '}else{Get-QualityText 'Spindle adjustment: ' 'Ajuste de rotação: '}
    $feedLabel=if(Test-PlaybackTooltipEstimated $series.Feed $Seconds){Get-QualityText 'Estimated feed adjustment: ' 'Ajuste de avanço estimado: '}else{Get-QualityText 'Feed adjustment: ' 'Ajuste de avanço: '}
    return (Format-AnnotationTime $Seconds)+[Environment]::NewLine+$qualityLabel+(Get-PlaybackInterpolationRangeText $series.Quality $Seconds -Quality)+[Environment]::NewLine+$spindleLabel+(Get-PlaybackInterpolationRangeText $series.Spindle $Seconds)+' %'+[Environment]::NewLine+$feedLabel+(Get-PlaybackInterpolationRangeText $series.Feed $Seconds)+' %'
}

<#
.SYNOPSIS
Formats the lower endpoint of the current tenth-step interval for the tooltip only.
#>
function Get-PlaybackInterpolationRangeText {
    param($Points,[double]$Seconds,[switch]$Quality)
    $value=Get-PlaybackInterpolatedValue $Points $Seconds -Quality:$Quality
    if($null -eq $value){return '-'}
    $text=([double]$value).ToString('0.0',[Globalization.CultureInfo]::CurrentCulture)
    for($i=0;$i -lt $Points.Count-1;$i++){
        $a=$Points[$i];$b=$Points[$i+1]
        if($Seconds -lt $a.Time -or $Seconds -ge $b.Time){continue}
        if(($b.PSObject.Properties['Step'] -and $b.Step) -or $null -eq $a.Value -or $null -eq $b.Value -or $a.Value -eq $b.Value -or ($Quality -and ($a.Value -eq 0 -or $b.Value -eq 0))){return $text}
        $next=[Math]::Round($value+[Math]::Sign($b.Value-$a.Value)/10.0,1,[MidpointRounding]::AwayFromZero)
        $next=if($a.Value -lt $b.Value){[Math]::Min($next,$b.Value)}else{[Math]::Max($next,$b.Value)}
        return ([Math]::Min([double]$value,[double]$next)).ToString('0.0',[Globalization.CultureInfo]::CurrentCulture)
    }
    return $text
}
