#Requires -Version 5.1
# Read-only conversion of authoring annotations into atomic playback occurrences.

. (Join-Path $PSScriptRoot 'Playback_Interpolation.ps1')

# Analyzer contexts are derived from playback intervals; device occurrences stay original.
<#
.SYNOPSIS
Builds tenth-step source contexts and marks exact quality and adjustment boundaries for service-side delivery intervals.
#>
function Get-PlaybackAnalyzerContexts {
    param($Entries,[AllowEmptyCollection()][object[]]$Items,[double]$Duration,[double]$From,[double]$To,[switch]$Initial)
    $series=Get-PlaybackInterpolationSeries $Entries $Items $Duration
    $positions=@($To)
    if($Initial){$positions+= $From}
    $positions+=@(Get-PlaybackInterpolationPositions $series $From $To)
    foreach($entry in $Entries){$at=[double]$entry.timestamp_seconds;if($at -gt $From -and $at -le $To){$positions+=$at}}
    foreach($item in $Items){$at=[double]$item.timestamp_seconds;if($at -gt $From -and $at -le $To){$positions+=$at}}
    foreach($at in @($positions|Sort-Object -Unique)){
        $projected=Get-ProjectedRecordingContextAt $Entries $Items $at
        $context=ConvertTo-PlaybackAnalysisContext $projected.context
        # Source context timestamps describe the operator/Driver observation, not this
        # effective Analyzer transition. The service stamps each frame from its position.
        foreach($property in @($context.PSObject.Properties|Where-Object {$_.Name -ieq 'OccurredAtUtc'})){
            $context.PSObject.Properties.Remove($property.Name)
        }
        $values=Get-PlaybackInterpolatedValues $series $at
        $context|Add-Member NoteProperty QualityClassification $values.Quality -Force
        $context|Add-Member NoteProperty SpindleOverridePercent $values.Spindle -Force
        $context|Add-Member NoteProperty FeedOverridePercent $values.Feed -Force
        [pscustomobject]@{positionSeconds=[double]$at;context=$context;
            qualityBoundary=(@($series.Quality|Where-Object {[Math]::Abs($_.Time-$at) -lt 1e-8}).Count -gt 0);
            spindleBoundary=(@($series.Spindle|Where-Object {[Math]::Abs($_.Time-$at) -lt 1e-8}).Count -gt 0);
            feedBoundary=(@($series.Feed|Where-Object {[Math]::Abs($_.Time-$at) -lt 1e-8}).Count -gt 0)}
    }
}

<#
.SYNOPSIS
Copies an annotation into an atomic occurrence without rewriting the recording.
#>
function New-PlaybackOccurrence($Source,[string]$Occurrence,$Value){
    $copy=$Source|ConvertTo-Json -Depth 40|ConvertFrom-Json
    $copy|Add-Member NoteProperty id ([string]$Source.id+':'+$Occurrence) -Force
    $copy|Add-Member NoteProperty occurrence $Occurrence -Force
    $copy|Add-Member NoteProperty value $Value -Force
    return $copy
}

<#
.SYNOPSIS
Projects actual changes while excluding synthetic adjustments from initial snapshots; wire events stay original.
#>
function Get-PlaybackContextOccurrences {
    param($Items)
    foreach($item in @($Items)){
        foreach($event in @(ConvertTo-PlaybackOccurrences @($item))){
            $event
        }
    }
}

<#
.SYNOPSIS
Expands legacy machine activities and adjustments while preserving existing atomic events.
#>
function ConvertTo-PlaybackOccurrences($Items){
    foreach($item in @($Items)){
        if(-not $item){continue}
        $canonical=[string]$item.occurrence
        $initial=[double]$item.timestamp_seconds -eq 0 -or $canonical -in @('ExecutionStarted','InitialContextProvided')
        if($canonical){$item}
        elseif($item.event_changes.quality){New-PlaybackOccurrence $item 'QualityClassificationChanged' ([int]$item.quality)}
        if($item.event_changes.machine_state -and $canonical -notin @('MachineStateChanged','MachineActivityChanged','ToolChange','ToolMeasurement','ExecutionStarted','ExecutionCompleted','EmergencyStopped')){
            switch([string]$item.machine_state){
                'tool_change' {New-PlaybackOccurrence $item 'ToolChange' $null;New-PlaybackOccurrence $item 'MachineActivityChanged' 4}
                'tool_measurement' {New-PlaybackOccurrence $item 'ToolMeasurement' $null;New-PlaybackOccurrence $item 'MachineActivityChanged' 5}
                'machining' {New-PlaybackOccurrence $item 'MachineStateChanged' 2;New-PlaybackOccurrence $item 'MachineActivityChanged' 3}
                'idle' {New-PlaybackOccurrence $item 'MachineStateChanged' 1;New-PlaybackOccurrence $item 'MachineActivityChanged' 1}
                'running' {New-PlaybackOccurrence $item 'MachineStateChanged' 2}
                'paused' {New-PlaybackOccurrence $item 'MachineStateChanged' 3}
                'stopped' {New-PlaybackOccurrence $item 'MachineStateChanged' 4}
                'alarm' {New-PlaybackOccurrence $item 'MachineStateChanged' 5}
                'unknown' {New-PlaybackOccurrence $item 'MachineStateChanged' 0;New-PlaybackOccurrence $item 'MachineActivityChanged' 0}
            }
        }
        if(-not $initial -and $canonical -notin @('SpindleAdjusted','ContextChanged') -and $null -ne $item.parameter_changes.SpindleSpeed -and @($item.parameter_changes.SpindleSpeed).Count -gt 0){New-PlaybackOccurrence $item 'SpindleAdjusted' $item.parameters.SpindleSpeed.AdjustmentPercent}
        if(-not $initial -and $canonical -notin @('FeedAdjusted','ContextChanged') -and $null -ne $item.parameter_changes.FeedRate -and @($item.parameter_changes.FeedRate).Count -gt 0){New-PlaybackOccurrence $item 'FeedAdjusted' $item.parameters.FeedRate.AdjustmentPercent}
    }
}

<#
.SYNOPSIS
Normalizes historical strategy designations before transmission, including to older services.
#>
function ConvertTo-PlaybackAnalysisContext($Context){
    $copy=$Context|ConvertTo-Json -Depth 40|ConvertFrom-Json
    if($copy.Strategy -is [string] -and -not [string]::IsNullOrWhiteSpace($copy.Strategy)){
        $number=0.0
        $options=@((Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Context_EnumOptions.json') -Raw -Encoding UTF8|ConvertFrom-Json).Strategy)
        $known=@($options|ForEach-Object{$_.Value})
        $key=[regex]::Replace([string]$copy.Strategy,'[^a-zA-Z0-9]','')
        $canonical=@($options|Where-Object {$_.Value -ieq $key})
        if($canonical.Count -eq 1){$copy.Strategy=[string]$canonical[0].Value}
        if($copy.Strategy -notin $known -and -not [double]::TryParse($copy.Strategy,[ref]$number)){
            $label=[string]$copy.Strategy
            $copy|Add-Member NoteProperty Strategy 'Other' -Force
            $note='Recorded strategy: '+$label
            if($copy.Notes){$note=[string]$copy.Notes+[Environment]::NewLine+$note}
            $copy|Add-Member NoteProperty Notes $note -Force
        }
    }
    return $copy
}
