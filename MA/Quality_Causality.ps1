#Requires -Version 5.1

<#
.SYNOPSIS
Lists eligible actions since the preceding assessment, using their original timestamps.
#>
function Get-RecordingQualityCandidates {
    param($Items,[double]$Seconds,[string]$ExcludeId='')
    $ordered=@($Items|Where-Object {[double]$_.timestamp_seconds -le $Seconds}|Sort-Object timestamp_seconds,created_at_utc,id)
    $last=-1.0
    foreach($e in $ordered){
        if($e.id -eq $ExcludeId){continue}
        if($e.occurrence -eq 'QualityClassificationChanged'){
            $value=if($null -ne $e.value){Convert-RecordingQualityValue $e.value}else{Convert-RecordingQualityValue $e.quality}
            if($value -ne 0){$last=[Math]::Max($last,[double]$e.timestamp_seconds)}
        }elseif(-not $e.occurrence -and $e.event_changes.quality){
            $value=Convert-RecordingQualityValue $e.quality
            if($value -ne 0){$last=[Math]::Max($last,[double]$e.timestamp_seconds)}
        }
    }
    $start=if($last -lt 0){$ordered | Where-Object occurrence -eq 'ExecutionStarted' | Select-Object -First 1}
    $result=@()
    foreach($e in $ordered){
        $at=[double]$e.timestamp_seconds
        $kind=if($e.event_changes.machine_state -and $e.machine_state -eq 'tool_change'){'ToolChange'}else{[string]$e.occurrence}
        if($e.id -eq $ExcludeId -or $at -le $last -or ($kind -notin @('ToolChange','SpindleAdjusted','FeedAdjusted','ToolDamaged') -and ($null -eq $start -or $e.id -ne $start.id))){continue}
        $effective=$at

        $result+=[pscustomobject]@{Id=[string]$e.id;Occurrence=$kind;Time=$at;Effective=$effective}
    }
    return @($result|Sort-Object @{Expression='Time';Descending=$true},Id)
}

<#
.SYNOPSIS
Builds effective quality points, holding the previous value until a causal step.
#>
function Get-RecordingQualityCurve {
    param($Items,[double]$Duration,[int]$InitialQuality=0)
    $points=@{};$previous=-1.0
    if($InitialQuality -gt 0 -or @($Items | Where-Object occurrence -eq 'ExecutionStarted').Count -gt 0){$points[[double]0]=[pscustomobject]@{Time=0.0;Value=[double]$InitialQuality;Quality=$InitialQuality;Step=$false}}
    foreach($e in @($Items|Where-Object {$_.occurrence -eq 'QualityClassificationChanged' -or (-not $_.occurrence -and $_.event_changes.quality)}|Sort-Object timestamp_seconds,created_at_utc,id)){
        $at=[double]$e.timestamp_seconds;if($at -lt 0 -or $at -gt $Duration){continue}
        if($InitialQuality -gt 0 -and $at -eq 0 -and -not $e.occurrence){continue}
        $value=if($e.occurrence -eq 'QualityClassificationChanged' -and $null -ne $e.value){Convert-RecordingQualityValue $e.value}else{Convert-RecordingQualityValue $e.quality}
        $mode=if($e.PSObject.Properties['qualityTransition']){[string]$e.qualityTransition.mode}else{'0'}
        $step=$mode -in @('1','AtEvent','2','AtAssessment');$effective=$at
        if($mode -in @('1','AtEvent')){
            $cause=@(Get-RecordingQualityCandidates $Items $at ([string]$e.id)|Where-Object Id -eq ([string]$e.qualityTransition.causeEventId))
            if($cause.Count -eq 1){$effective=[double]$cause[0].Effective}
            elseif($e.qualityTransition.PSObject.Properties['sourceClipped'] -and $e.qualityTransition.sourceClipped -eq $true -and $null -ne $e.qualityTransition.effectivePositionSeconds){$effective=[Math]::Max(0,[Math]::Min($at,[double]$e.qualityTransition.effectivePositionSeconds))}
            else{throw (Get-QualityText 'The selected quality cause is unavailable.' 'O evento associado à classificação não está disponível.')}
        }
        if($step){
            if(-not $points.Count -and $effective -gt 0){$points[[double]0]=[pscustomobject]@{Time=0.0;Value=0.0;Quality=0;Step=$false}}
            foreach($reset in @($points.Values | Where-Object {$_.Value -eq 0 -and $_.Time -ge $effective -and $_.Time -le $at})){ $points.Remove($reset.Time) }
            if($effective -lt $previous){throw 'Quality transitions overlap a preceding assessment.'}
            $points[$effective]=[pscustomobject]@{Time=$effective;Value=[double]$value;Quality=[int]$value;Step=$true}
        }
        $points[$at]=[pscustomobject]@{Time=$at;Value=[double]$value;Quality=[int]$value;Step=($step -and $effective -eq $at)}
        if($value -ne 0){$previous=$at}
    }
    # Keep the last rating up to the start of the final inactive interval.
    $idle=$null
    foreach($event in @($Items | Where-Object {$_.occurrence -in @('ExecutionStarted','MachineActivityChanged')} | Sort-Object timestamp_seconds,created_at_utc)){
        $time=[double]$event.timestamp_seconds
        if($time -lt 0 -or $time -gt $Duration){continue}
        if($event.occurrence -eq 'ExecutionStarted'){$idle=$null}
        elseif([string]$event.value -in @('Idle','1')){if($null -eq $idle){$idle=$time}}
        elseif([string]$event.value -in @('Unknown','WarmUp','Machining','ToolChange','ToolMeasurement','0','2','3','4','5')){$idle=$null}
    }
    if($null -ne $idle){
        foreach($time in @($points.Keys | Where-Object {$_ -ge $idle})){$points.Remove($time)}
        $points[$idle]=[pscustomobject]@{Time=$idle;Value=0.0;Quality=0;Step=$true}
    }
    return @($points.Values|Sort-Object Time)
}

<#
.SYNOPSIS
Describes the assessment governing the hovered interval without changing quality values.
#>
function Get-RecordingQualityTransitionText {
    param($Assessments,$Items,[double]$Seconds)
    $ordered=@($Assessments)
    if(-not $ordered.Count){return (Get-QualityText 'No classification' 'Sem classificação')}
    $target=@($ordered|Where-Object {[double]$_.timestamp_seconds -gt $Seconds}|Select-Object -First 1)
    $assessment=if($target.Count){$target[0]}else{$ordered[-1]}
    $association=if($assessment.PSObject.Properties['qualityTransition']){$assessment.qualityTransition}else{$null}
    if([string]$association.mode -in @('1','AtEvent')){
        $cause=@($Items|Where-Object id -eq ([string]$association.causeEventId)|Select-Object -First 1)
        if($cause.Count){
            $event=$cause[0];$kind=if($event.event_changes.machine_state -and $event.machine_state -eq 'tool_change'){'ToolChange'}else{[string]$event.occurrence}
            $name=switch($kind){'ToolChange'{Get-QualityText 'Tool change' 'Troca de ferramenta'}'FeedAdjusted'{Get-QualityText 'Feed adjustment' 'Ajuste de avanço'}'SpindleAdjusted'{Get-QualityText 'Spindle adjustment' 'Ajuste de rotação'}'ToolDamaged'{Get-QualityText 'Tool damage / lost insert' 'Dano da ferramenta / perda de pastilha'}default{$kind}}
            return (Get-QualityText 'Event — ' 'Evento — ')+$name+' — '+(Format-AnnotationTime ([double]$event.timestamp_seconds))
        }
        return (Get-QualityText 'Event — ' 'Evento — ')+[string]$association.causeEventId
    }
    if([string]$association.mode -in @('2','AtAssessment')){return (Get-QualityText 'At assessment' 'No instante da classificação')}
    return (Get-QualityText 'Gradual' 'Gradual')
}

<#
.SYNOPSIS
Adds a hidden-by-default cause selector to the recording assessment dialog.
#>
function Add-RecordingQualityCauseEditor {
    param($Dialog)
    $label=New-Object Windows.Forms.Label;$label.Text=Get-QualityText 'Classification association' 'Associação da classificação';$label.Visible=$false
    $combo=New-Object Windows.Forms.ComboBox;$combo.DropDownStyle='DropDownList';$combo.DisplayMember='Label';$combo.Visible=$false
    $Dialog.Controls.Add($label);$Dialog.Controls.Add($combo)
    $Dialog.Tag.CauseLabel=$label;$Dialog.Tag.CauseCombo=$combo;$Dialog.Tag.CauseManual=$false;$Dialog.Tag.CauseLoaded=$false
    $combo.Add_SelectionChangeCommitted({param($sender,$eventArgs)$sender.FindForm().Tag.CauseManual=$true})
}

<#
.SYNOPSIS
Refreshes the simple recording cause selector and returns its required layout height.
#>
function Update-RecordingQualityCauseEditor {
    param($Dialog)
    $c=$Dialog.Tag;if(-not $c.CauseCombo){return 0}
    $isQuality=$null -ne $c.Occurrence.SelectedItem -and $c.Occurrence.SelectedItem.id -eq 'QualityClassificationChanged'
    $exclude=if($c.Old){[string]$c.Old.id}else{''}
    $choices=@(if($isQuality -and $c.TimeValid){Get-RecordingQualityCandidates $c.State.Items ([double]$c.Time) $exclude})
    $selected=if($c.CauseCombo.SelectedItem){[string]$c.CauseCombo.SelectedItem.Id}else{$null}
    if(-not $c.CauseLoaded -and $c.Old -and $c.Old.PSObject.Properties['qualityTransition']){
        $c.CauseManual=$true;$selected=if([string]$c.Old.qualityTransition.mode -in @('1','AtEvent')){[string]$c.Old.qualityTransition.causeEventId}else{''}
    }
    $c.CauseLoaded=$true;$c.CauseCombo.Items.Clear()
    foreach($choice in $choices){
        $name=switch($choice.Occurrence){'ExecutionStarted'{Get-QualityText 'Execution started' 'Início de execução'}'ToolChange'{Get-QualityText 'Tool change' 'Troca de ferramenta'}'FeedAdjusted'{Get-QualityText 'Feed adjustment' 'Ajuste de avanço'}'SpindleAdjusted'{Get-QualityText 'Spindle adjustment' 'Ajuste de rotação'}default{Get-QualityText 'Tool damage' 'Dano da ferramenta/pastilha'}}
        [void]$c.CauseCombo.Items.Add([pscustomobject]@{Id=$choice.Id;Effective=$choice.Effective;Label=($name+' — '+(Format-AnnotationTime $choice.Time))})
    }
    [void]$c.CauseCombo.Items.Add([pscustomobject]@{Id='';Effective=$null;Label=(Get-QualityText 'No association' 'Sem associação')})
    $index=$c.CauseCombo.Items.Count-1
    if($c.CauseManual){$found=$false;for($i=0;$i -lt $c.CauseCombo.Items.Count;$i++){if($c.CauseCombo.Items[$i].Id -eq $selected){$index=$i;$found=$true;break}};if(-not $found){$c.CauseManual=$false}}
    $c.CauseCombo.SelectedIndex=$index;$show=$isQuality -and $choices.Count -gt 0;$c.CauseCombo.Visible=$show;$c.CauseLabel.Visible=$show
    if($show){return 34};return 0
}
