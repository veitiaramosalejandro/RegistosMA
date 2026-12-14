# Local, confirmed aliases and an idempotent metadata identity upgrade.
function Get-RecordingMachineNames([string]$Folder){
    $names=@();$path=Join-Path $Folder 'contexts.json'
    if(Test-Path -LiteralPath $path){
        $data=Get-Content -LiteralPath $path -Raw -Encoding UTF8|ConvertFrom-Json
        foreach($entry in @($data.contexts)){foreach($name in @($entry.context.MachineName,$entry.context.Machine)){if($name){$names+=([string]$name).Trim()}}}
    }
    $path=Join-Path $Folder 'metadata.json'
    if(Test-Path -LiteralPath $path){
        $meta=Get-Content -LiteralPath $path -Raw -Encoding UTF8|ConvertFrom-Json
        foreach($name in @($meta.MachineName,$meta.Context.MachineName,$meta.Context.Machine)){if($name){$names+=([string]$name).Trim()}}
    }
    return @($names|Sort-Object -Unique)
}
function Find-RecordingMachineAliasIdentity($Names,$Aliases){
    if(-not @($Names).Count){return [guid]::Empty}
    $resolved=@()
    foreach($name in $Names){
        $ids=@($Aliases|Where-Object{$_.Name -eq $name -or ($_.MachineName -and $_.MachineName -eq $name)}|ForEach-Object{[guid]$_.MachineId}|Sort-Object -Unique)
        if($ids.Count -gt 1){throw (Get-BroadcastText 'Conflicting recording machine aliases.' 'Os aliases da máquina da gravação são contraditórios.')}
        if($ids.Count -eq 0 -or $ids[0] -eq [guid]::Empty){return [guid]::Empty}
        $resolved+=$ids[0]
    }
    $resolved=@($resolved|Sort-Object -Unique)
    if($resolved.Count -ne 1){throw (Get-BroadcastText 'The recording identifies different machines.' 'A gravação identifica máquinas diferentes.')}
    return [guid]$resolved[0]
}
function Save-RecordingMachineIdentity([string]$Folder,[guid]$MachineId,[string]$MachineName){
    if($MachineId -eq [guid]::Empty){throw 'Empty recording MachineId.'}
    $path=Join-Path $Folder 'metadata.json'
    if(-not [IO.File]::Exists($path)){return $false}
    $lease=$null;$temp=$null
    try{
        $lease=[IO.File]::Open(($path+'.identity.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
        $original=[IO.File]::ReadAllText($path,[Text.Encoding]::UTF8)
        Add-Type -AssemblyName System.Web.Extensions
        $json=New-Object Web.Script.Serialization.JavaScriptSerializer;$json.MaxJsonLength=[int]::MaxValue;$json.RecursionLimit=256
        $data=$json.DeserializeObject($original)
        if($data -isnot [Collections.IDictionary]){throw 'Invalid recording metadata object.'}
        $idKey=@($data.Keys|Where-Object{$_ -eq 'MachineId'}|Select-Object -First 1)
        $nameKey=@($data.Keys|Where-Object{$_ -eq 'MachineName'}|Select-Object -First 1)
        $idKey=if($idKey.Count){[string]$idKey[0]}else{'MachineId'}
        $nameKey=if($nameKey.Count){[string]$nameKey[0]}else{'MachineName'}
        $old=[guid]::Empty
        if($data[$idKey]){
            if(-not [guid]::TryParse([string]$data[$idKey],[ref]$old) -or ($old -ne [guid]::Empty -and $old -ne $MachineId)){throw 'Recording metadata already identifies another machine.'}
            if($old -eq $MachineId){return $false}
        }
        $data[$idKey]=$MachineId.ToString('D')
        if($MachineName){$data[$nameKey]=$MachineName}
        $temp=$path+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
        [IO.File]::WriteAllText($temp,$json.Serialize($data)+[Environment]::NewLine,(New-Object Text.UTF8Encoding($true)))
        if([IO.File]::ReadAllText($path,[Text.Encoding]::UTF8) -cne $original){throw 'Recording metadata changed during identity upgrade.'}
        $backup=Join-Path $Folder 'metadata.before-machine-id.json'
        if([IO.File]::Exists($backup)){[IO.File]::Replace($temp,$path,[NullString]::Value)}else{[IO.File]::Replace($temp,$path,$backup)}
        $temp=$null
        return $true
    }finally{if($temp -and [IO.File]::Exists($temp)){[IO.File]::Delete($temp)};if($lease){$lease.Dispose()}}
}
function Start-RecordingMachineDirectoryLookup($Config){
    Initialize-PlaybackAnalyzer
    return [MachiningMonitor.PlaybackAnalyzerClient]::ReadMachinesAsync(('https://'+$Config.AnalyzerHost+':'+$Config.AnalyzerPort),$Config.ServiceApiKey,$Config.ServiceCertificateSha256)
}
