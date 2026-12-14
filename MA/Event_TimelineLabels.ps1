#Requires -Version 5.1

<#
.SYNOPSIS
Returns the fixed English timeline abbreviation for each supported occurrence.
#>
function Get-TimelineOccurrenceAbbreviation {
    param([string]$Occurrence)
    $codes=@{Unknown='?';ExecutionStarted='ES';ExecutionPaused='EP';ExecutionCompleted='EC';EmergencyStopped='EA';SpindleAdjusted='S';FeedAdjusted='F';ToolChange='TC';AlarmRaised='AR';AlarmCleared='AC';QualityClassificationChanged='Q';ActualSpindleSpeedChanged='AS';ActualFeedRateChanged='AF';SPowerChanged='SP';WPowerChanged='WP';ToolUsageTimeChanged='TU';ToolRemainingUsePercentChanged='TR';ToolMeasurement='TM';MachineActivityChanged='MA';MachineStateChanged='MS';ContextChanged='C';InitialContextProvided='IC';ToolDamaged='TD'}
    if($codes.ContainsKey($Occurrence)){return $codes[$Occurrence]}
    return '?'
}

<#
.SYNOPSIS
Expands display markers without changing stored annotations, caching by event-array identity.
#>
function Get-TimelineOccurrenceMarkers {
    param($Items)
    foreach($cache in @($script:TimelineOccurrenceCaches)){
        if($cache -and [object]::ReferenceEquals($cache.Items,$Items)){return $cache.Markers}
    }
    $markers=@(foreach($item in @($Items)){
        # A canonical occurrence describes one actual event. Its context/masks may
        # contain initial parameter values, which must not fabricate extra adjustments.
        $atomic=@(if($item.occurrence){$item}else{ConvertTo-PlaybackOccurrences @($item)})
        if(-not $item.occurrence -and [double]$item.timestamp_seconds -eq 0){
            # Historical zero-position snapshots initialize parameters; explicit
            # SpindleAdjusted/FeedAdjusted events at zero remain genuine adjustments.
            $atomic=@($atomic|Where-Object {$_.occurrence -notin @('SpindleAdjusted','FeedAdjusted')})
            if(-not $atomic.Count -and ($item.parameter_changes.SpindleSpeed -or $item.parameter_changes.FeedRate)){
                $atomic=@([pscustomobject]@{timestamp_seconds=0.0;occurrence='InitialContextProvided';value=$item.parameters})
            }
        }
        if(-not $atomic.Count){$atomic=@($item)}
        foreach($event in $atomic){
            [pscustomobject]@{Time=[double]$event.timestamp_seconds;Occurrence=[string]$event.occurrence;Code=(Get-TimelineOccurrenceAbbreviation $event.occurrence);Value=$event.value;Quality=$event.quality}
        }
    })
    $markers=@($markers|Sort-Object Time)
    $script:TimelineOccurrenceCaches=@(@($script:TimelineOccurrenceCaches|Select-Object -Last 3)+@{Items=$Items;Markers=$markers})
    return $markers
}

<#
.SYNOPSIS
Draws non-overlapping occurrence labels above their original event lines.
#>
function Draw-TimelineOccurrenceLabels {
    param($State,$Graphics)
    $range=Get-TimelineRange $State;$width=$State.Timeline.ClientSize.Width
    $font=New-Object Drawing.Font($State.Timeline.Font.FontFamily,7,[Drawing.FontStyle]::Regular)
    try{
        $right=-10.0
        foreach($marker in @(Get-TimelineOccurrenceMarkers $State.Items)){
            $x=$range.X+$marker.Time/$State.Duration*($range.Y-$range.X)
            if($x -lt 0 -or $x -gt $width){continue}
            $size=$Graphics.MeasureString($marker.Code,$font)
            $left=[Math]::Max(0,[Math]::Min($width-$size.Width,$x-$size.Width/2))
            if($left -lt $right+2){continue}
            $color=[Drawing.Color]::CornflowerBlue
            if($marker.Occurrence -eq 'QualityClassificationChanged'){
                $value=if($null -ne $marker.Value){$marker.Value}else{$marker.Quality}
                $color=Get-QualityColor (Convert-RecordingQualityValue $value)
            }
            $brush=New-Object Drawing.SolidBrush($color)
            try{$Graphics.DrawString($marker.Code,$font,$brush,[single]$left,[single]0)}finally{$brush.Dispose()}
            $right=$left+$size.Width
        }
    }finally{$font.Dispose()}
}

<#
.SYNOPSIS
Lists nearby occurrences using localized names while retaining their fixed English codes.
#>
function Get-TimelineOccurrenceTooltip {
    param($State,[double]$X)
    $range=Get-TimelineRange $State;$options=@(Get-EventOccurrenceOptions)
    foreach($marker in @(Get-TimelineOccurrenceMarkers $State.Items)){
        $at=$range.X+$marker.Time/$State.Duration*($range.Y-$range.X)
        if($at -lt 0 -or $at -gt $State.Timeline.ClientSize.Width -or [Math]::Abs($X-$at) -gt 6){continue}
        $name=@($options|Where-Object id -eq $marker.Occurrence|Select-Object -First 1)
        $text=if($name.Count){$name[0].label}else{Get-QualityText 'Unknown occurrence' 'Ocorrência desconhecida'}
        $text=switch($marker.Occurrence){
            'QualityClassificationChanged' {Get-QualityText 'Recorded quality classification' 'Classificação registada'}
            'SpindleAdjusted' {Get-QualityText 'Recorded spindle adjustment' 'Ajuste de rotação registado'}
            'FeedAdjusted' {Get-QualityText 'Recorded feed adjustment' 'Ajuste de avanço registado'}
            default {$text}
        }
        $value=Format-TimelineOccurrenceValue $marker.Occurrence $marker.Value
        if($value){$text+=': '+$value}
        $marker.Code+' — '+$text+' — '+(Format-AnnotationTime $marker.Time)
    }
}

<#
.SYNOPSIS
Formats scalar event values with localized enums and units, omitting context and structured payloads.
#>
function Format-TimelineOccurrenceValue {
    param([string]$Occurrence,$Value)
    if($null -eq $Value){return ''}
    if($Occurrence -in @('ExecutionStarted','ContextChanged','InitialContextProvided','ToolChange')){return ''}
    # ConvertFrom-Json strings can carry PSObject properties such as Length. Check
    # scalar types first instead of treating those properties as context fields.
    if($Value -isnot [string] -and $Value -isnot [ValueType]){return ''}
    if($Value -is [string] -and $Value.TrimStart() -match '^[\{\[]'){
        try{$null=ConvertFrom-Json -InputObject $Value -ErrorAction Stop;return ''}catch{}
    }
    if($Occurrence -eq 'QualityClassificationChanged'){return (Get-QualityDisplay (Convert-RecordingQualityValue $Value))}
    if($Occurrence -in @('MachineStateChanged','MachineActivityChanged')){
        $options=if($Occurrence -eq 'MachineStateChanged'){@((Get-MachineStates).states)}else{@((Get-MachineActivities).activities)}
        $index=0
        foreach($option in $options){
            if([string]$Value -eq [string]$index -or ([string]$Value -replace '_','') -ieq ($option.id -replace '_','')){return $option.label}
            $index++
        }
    }
    $text=if($Value -is [ValueType] -and $Value -isnot [bool]){([double]$Value).ToString('0.########',[Globalization.CultureInfo]::CurrentCulture)}else{[string]$Value}
    $unit=switch($Occurrence){
        {$_ -in @('SpindleAdjusted','FeedAdjusted','SPowerChanged','WPowerChanged')} {' %'}
        'ActualSpindleSpeedChanged' {' rpm'}
        'ActualFeedRateChanged' {' mm/min'}
        'ToolUsageTimeChanged' {' min'}
        'ToolRemainingUsePercentChanged' {' %'}
        default {''}
    }
    return $text+$unit
}

