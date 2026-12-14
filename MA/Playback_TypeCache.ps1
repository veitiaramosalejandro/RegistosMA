
. (Join-Path $PSScriptRoot 'Ui_Text.ps1')



# Windows PowerShell v388: reuse native helpers across isolated recording processes.
# The content key includes the source, explicit references and runtime identity.
function Import-PlaybackType {
    [CmdletBinding(DefaultParameterSetName='Source')]
    param([Parameter(Mandatory=$true)][string]$TypeName,
        [Parameter(Mandatory=$true,ParameterSetName='Source')][string]$TypeDefinition,
        [Parameter(Mandatory=$true,ParameterSetName='File')][string]$Path,
        [string[]]$ReferencedAssemblies=@())
    if($TypeName -as [type]){return}
    if($PSCmdlet.ParameterSetName -eq 'File'){$TypeDefinition=[IO.File]::ReadAllText($Path)}
    $compile=@{TypeDefinition=$TypeDefinition;ErrorAction='Stop'}
    if($ReferencedAssemblies.Count){$compile.ReferencedAssemblies=$ReferencedAssemblies}
    $root=$env:MACHININGMONITOR_TYPE_CACHE
    if(-not $root){$root=Join-Path $PSScriptRoot 'CompiledHelpers'}
    $lease=$null;$dll=$null
    try{
        $identity=$TypeName+'|'+$PSVersionTable.PSVersion.Major+'.'+$PSVersionTable.PSVersion.Minor+'|'+[Environment]::Version.ToString()+'|'+[IntPtr]::Size+'|'+($ReferencedAssemblies -join '|')+'|'+$TypeDefinition
        $sha=[Security.Cryptography.SHA256]::Create()
        try{$key=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($identity))).Replace('-','')}finally{$sha.Dispose()}
        $dll=Join-Path $root ($key+'.dll')
        if([IO.File]::Exists($dll)){
            try{Add-Type -Path $dll -ErrorAction Stop;if($TypeName -as [type]){return}}catch{}
        }
        # Production opens never compile to disk. Helpers are built with the package;
        # a missing/incompatible bundle uses the former in-memory fallback immediately.
        if($env:MACHININGMONITOR_BUILD_HELPERS -ne '1'){throw (Get-LocalizedUiText 'No compatible bundled helper.')}
        [void][IO.Directory]::CreateDirectory($root)
        $lease=[IO.File]::Open(($dll+'.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
        if([IO.File]::Exists($dll)){
            try{Add-Type -Path $dll -ErrorAction Stop;if($TypeName -as [type]){return}}catch{}
            [IO.File]::Delete($dll)
        }
        Add-Type @compile -OutputAssembly $dll
        if(-not ($TypeName -as [type])){Add-Type -Path $dll -ErrorAction Stop}
        if(-not ($TypeName -as [type])){throw ((Get-LocalizedUiText 'Unable to load helper: ')+$TypeName)}
        return
    }catch{
        # Read-only installations, unavailable caches and races retain the old behavior.
        if($lease -and $dll -and -not ($TypeName -as [type])){try{[IO.File]::Delete($dll)}catch{}}
        if($env:MACHININGMONITOR_BUILD_HELPERS -eq '1'){throw}
    }finally{if($lease){$lease.Dispose()}}
    if(-not ($TypeName -as [type])){Add-Type @compile}
}
