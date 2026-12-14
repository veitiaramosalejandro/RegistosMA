# Device classifications belong to the open recording, never to the live CNC execution.
function ConvertTo-PlaybackFeedbackText($Value){
    if($null -eq $Value){return ''}
    if($Value -is [array]){return [string]::Join(', ',[string[]]@($Value|ForEach-Object{if($null -eq $_){''}else{[Convert]::ToString($_,[Globalization.CultureInfo]::InvariantCulture)}}))}
    return [Convert]::ToString($Value,[Globalization.CultureInfo]::InvariantCulture)
}

function Get-PlaybackServiceCredentials($Runtime){
    if([int]$Runtime.PlaybackAIMode -ne 0){return $Runtime.Session}
    if(-not $Runtime.DeviceToken){
        $bytes=New-Object byte[] 32;$rng=[Security.Cryptography.RandomNumberGenerator]::Create()
        try{$rng.GetBytes($bytes)}finally{$rng.Dispose()}
        $Runtime.DeviceToken=[Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+','-').Replace('/','_')
        $Runtime.DeviceTokenUser='device_'+[guid]::NewGuid().ToString('N')
    }
    return [pscustomobject]@{Token=$Runtime.DeviceToken;TokenUser=$Runtime.DeviceTokenUser;TokenExpires=[datetime]::UtcNow.AddDays(3)}
}
function Get-PlaybackRecordingKey([string]$Folder){
    $sha=[Security.Cryptography.SHA256]::Create()
    try{return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes([IO.Path]::GetFullPath($Folder).ToUpperInvariant())))).Replace('-','')}
    finally{$sha.Dispose()}
}

function Save-PlaybackQualityFeedback {
    param([string]$Path,[object[]]$Feedback,[double]$Duration)
    # Read the latest disk version so a concurrent editor's changes are retained.
    $items=@(Read-QualityAnnotations $Path)
    $changed=$false
    foreach($entry in $Feedback){
        $event=$entry.event
        if($event -is [array]){
            $eventCandidates=@($event|Where-Object{$null -ne $_ -and $null -ne $_.PSObject.Properties['eventId']})
            if(-not $eventCandidates.Count){throw 'O serviço devolveu um evento de classificação sem EventId.'}
            $event=$eventCandidates[0]
        }
        $id=ConvertTo-PlaybackFeedbackText $event.eventId
        if($items|Where-Object{[string]$_.id -eq $id}){continue}
        $position=@($entry.positionSeconds);if($position.Count -ne 1){throw 'O serviço devolveu uma posição de classificação inválida.'};$at=[double]$position[0]
        if([double]::IsNaN($at) -or [double]::IsInfinity($at) -or $at -lt 0 -or $at -gt $Duration){throw 'Posição de classificação inválida.'}
        $notes=ConvertTo-PlaybackFeedbackText $event.notes
        $item=[pscustomobject][ordered]@{id=$id;timestamp_seconds=$at;quality=0;occurrence=[string]$event.occurrence;value=$event.value;machine_state='';observations=$notes;observations_format='manual';created_at_utc=([datetimeoffset]$event.occurredAtUtc).ToUniversalTime().ToString('o');source='control-device-playback'}
        Convert-RecordingEventEnums $item
        $isQuality=$item.occurrence -eq 'QualityClassificationChanged'
        if($isQuality){$item.quality=$item.value}
        $item|Add-Member NoteProperty event_changes ([pscustomobject]@{quality=$isQuality;machine_state=$false})
        if($event.qualityTransition){
            $transition=$event.qualityTransition|ConvertTo-Json -Depth 10|ConvertFrom-Json
            if([int]$transition.mode -eq 1){
                # Legacy wire occurrence IDs include a kind suffix; recover the original annotation ID.
                $cause=ConvertTo-PlaybackFeedbackText $entry.sourceCauseId
                if(-not ($items|Where-Object{[string]$_.id -eq $cause})){$cause=$cause -replace ':[A-Za-z]+$',''}
                if(-not ($items|Where-Object{[string]$_.id -eq $cause})){throw 'O evento associado já não existe na gravação.'}
                $transition|Add-Member NoteProperty causeEventId $cause -Force
                $transition|Add-Member NoteProperty effectivePositionSeconds ([double]$entry.causePositionSeconds) -Force
            }
            $item|Add-Member NoteProperty qualityTransition $transition
        }
        Test-QualityAnnotation $item;$items+=,$item;$changed=$true
    }
    if($changed){return @(Save-QualityAnnotations $Path $items -PassThru)}
    return $items
}

function Update-PlaybackQualityFeedback($State){
    $r=Get-ApplicationBroadcast
    if(-not $r -or -not $r.AnalyzerClient -or -not $r.AnalysisId -or $r.AnalysisId -eq [guid]::Empty){return}
    if($r.QualityAckTask){
        if(-not $r.QualityAckTask.IsCompleted){return}
        try{[void]$r.QualityAckTask.GetAwaiter().GetResult();$r.QualityFault=''}catch{$r.QualityFault=$_.Exception.GetBaseException().Message}
        $r.QualityAckTask=$null
    }
    if($r.QualityReadTask){
        if(-not $r.QualityReadTask.IsCompleted){return}
        $phase='ler feedback do serviço'
        try{
            $json=$r.QualityReadTask.GetAwaiter().GetResult()
            $feedback=@((ConvertFrom-Json ('{"items":'+$json+'}') -ErrorAction Stop).items)
            $r.QualityFault=''
            if($r.QualityReadSession -eq $r.AnalysisId -and $feedback.Count -and $State){
                $phase='guardar classificações na gravação'
                $State.Items=@(Save-PlaybackQualityFeedback -Path ([string]$State.Path) -Feedback ([object[]]$feedback) -Duration ([double]$State.Duration))
                $phase='recarregar contextos da gravação'
                $r.AnalysisContexts=@(Read-RecordingContexts $State.Split.Folder)
                $phase='calcular a posição de sincronização'
                $positions=@($feedback|ForEach-Object{[double]$_.positionSeconds})
                $from=($positions|Measure-Object -Minimum).Minimum
                $r.QualityResyncFrom=if($null -ne $r.QualityResyncFrom){[Math]::Min([double]$r.QualityResyncFrom,[double]$from)}else{$from}
                $phase='confirmar classificações ao serviço'
                $ids=[string[]]@($feedback|ForEach-Object{ConvertTo-PlaybackFeedbackText $_.event.eventId})
                $ackBody=ConvertTo-Json -InputObject $ids -Compress
                $r.QualityAckTask=$r.AnalyzerClient.QualityAsync([guid]$r.AnalysisMachineId,$r.AnalysisId,'ack',[string]$ackBody)
                $phase='atualizar a lista de eventos'
                if($State.List -and -not $State.List.IsDisposed){Update-QualityList $State;Update-QualityActionAvailability $State}
            }
        }catch{$r.QualityFault=$phase+': '+$_.Exception.GetBaseException().Message}
        finally{$r.QualityReadTask=$null;$r.QualityNext=[datetime]::UtcNow.AddMilliseconds(500)}
    }
    if(-not $r.QualityReadTask -and -not $r.QualityAckTask -and (!$r.QualityNext -or [datetime]::UtcNow -ge $r.QualityNext) -and $r.AnalyzerClient.HasStarted($r.AnalysisId)){
        $r.QualityReadSession=$r.AnalysisId
        $r.QualityReadTask=$r.AnalyzerClient.QualityAsync([guid]$r.AnalysisMachineId,$r.AnalysisId,'','')
    }
}

function Stop-PlaybackQualityFeedback($State){
    $r=Get-ApplicationBroadcast
    if(-not $r -or -not $r.AnalyzerClient -or -not $r.AnalysisId -or $r.AnalysisId -eq [guid]::Empty -or -not $State){return}
    try{
        # Stop acceptance first, then drain the last assessments before stopping the session.
        $close=$r.AnalyzerClient.QualityAsync([guid]$r.AnalysisMachineId,$r.AnalysisId,'close','{}')
        if(-not $close.Wait(5000)){return};[void]$close.GetAwaiter().GetResult()
        $read=$r.AnalyzerClient.QualityAsync([guid]$r.AnalysisMachineId,$r.AnalysisId,'','')
        if(-not $read.Wait(5000)){return}
        $json=$read.GetAwaiter().GetResult()
        $feedback=@((ConvertFrom-Json ('{"items":'+$json+'}') -ErrorAction Stop).items)
        if($feedback.Count){
            $State.Items=@(Save-PlaybackQualityFeedback -Path ([string]$State.Path) -Feedback ([object[]]$feedback) -Duration ([double]$State.Duration))
            $ids=[string[]]@($feedback|ForEach-Object{ConvertTo-PlaybackFeedbackText $_.event.eventId})
            $ackBody=ConvertTo-Json -InputObject $ids -Compress
            $ack=$r.AnalyzerClient.QualityAsync([guid]$r.AnalysisMachineId,$r.AnalysisId,'ack',[string]$ackBody);[void]$ack.Wait(5000)
        }
    }catch{$r.QualityFault=$_.Exception.GetBaseException().Message}
    # Unacknowledged items remain durable and can be recovered with the recording key.
}
