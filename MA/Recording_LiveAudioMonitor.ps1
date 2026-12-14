# Track packets from the actual external-audio input, independently of video progress.
if(-not ('MachiningMonitor.LiveSources284' -as [type])){
Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.IO;
using System.Text.RegularExpressions;
using System.Threading;
namespace MachiningMonitor {

 /// <summary>Represents the live sources284 used by the machining monitor workflow.</summary>
 public sealed class LiveSources284 : IDisposable {

  /// <summary>Stores the gate used by this component.</summary>
  readonly object gate=new object();

  /// <summary>Stores the clock used by this component.</summary>
  readonly Stopwatch clock=Stopwatch.StartNew();

  /// <summary>Stores the reader used by this component.</summary>
  readonly StreamReader reader;

  /// <summary>Stores the thread used by this component.</summary>
  readonly Thread thread;

  /// <summary>Stores the audio input used by this component.</summary>
  readonly int audioInput;

  /// <summary>Stores the last video used by this component.</summary>
  readonly double[] lastVideo;

  /// <summary>Stores the packets and video packets used by this component.</summary>
  long packets,videoPackets; 

  /// <summary>Stores the last audio used by this component.</summary>
  double lastAudio; 

  /// <summary>Stores the completed and output header used by this component.</summary>
  bool completed,outputHeader;

  /// <summary>Stores the output width and output height used by this component.</summary>
  int outputWidth,outputHeight;

  /// <summary>Stores the output video used by this component.</summary>
  static readonly Regex OutputVideo=new Regex(@"Video:.*?\b(\d{2,5})x(\d{2,5})(?:[, \[]|$)",RegexOptions.Compiled);

  /// <summary>Gets the output width.</summary>
  public int OutputWidth {get{lock(gate)return outputWidth;}}

  /// <summary>Gets the output height.</summary>
  public int OutputHeight {get{lock(gate)return outputHeight;}}

  /// <summary>Stores the packet used by this component.</summary>
  static readonly Regex Packet=new Regex(@"demuxer -> ist_index:(\d+):\d+ type:(audio|video)(?:\s|$)",RegexOptions.Compiled);

  /// <summary>Gets the packets.</summary>
  public long Packets {get{lock(gate)return packets;}}

  /// <summary>Gets the video packets.</summary>
  public long VideoPackets {get{lock(gate)return videoPackets;}}

  /// <summary>Gets the max video idle seconds.</summary>
  public double MaxVideoIdleSeconds {get{lock(gate){double result=0;foreach(double last in lastVideo)result=Math.Max(result,clock.Elapsed.TotalSeconds-last);return result;}}}

  /// <summary>Gets the idle seconds.</summary>
  public double IdleSeconds {get{lock(gate)return Math.Max(0,clock.Elapsed.TotalSeconds-lastAudio);}}

  /// <summary>Gets the completed.</summary>
  public bool Completed {get{lock(gate)return completed;}}

  /// <summary>Initializes the live sources284 instance.</summary>
  public LiveSources284(StreamReader input,int inputIndex){
   reader=input;audioInput=inputIndex;lastVideo=new double[inputIndex];thread=new Thread(Read);thread.IsBackground=true;thread.Start();
  }

  /// <summary>Reads the operation for this workflow.</summary>
  void Read(){
   try {
    string line;
    while((line=reader.ReadLine())!=null){
     if(line.Contains("Output #0"))outputHeader=true;
     if(outputHeader){Match size=OutputVideo.Match(line);if(size.Success){lock(gate){outputWidth=int.Parse(size.Groups[1].Value);outputHeight=int.Parse(size.Groups[2].Value);}}}
     Match m=Packet.Match(line);
     if(m.Success){
      if(m.Groups[2].Value=="video"){int index=int.Parse(m.Groups[1].Value);if(index<lastVideo.Length){lock(gate){videoPackets++;lastVideo[index]=clock.Elapsed.TotalSeconds;}}}
      else if(int.Parse(m.Groups[1].Value)==audioInput){lock(gate){packets++;lastAudio=clock.Elapsed.TotalSeconds;}}
     }
    }
   }catch(IOException){}catch(ObjectDisposedException){}
   finally{lock(gate)completed=true;}
  }

  /// <summary>Releases resources owned by this instance.</summary>
  public void Dispose(){
   if(!thread.Join(1000)){reader.Dispose();thread.Join(1000);}
   clock.Stop();
  }
 }
}
'@
}

<#
.SYNOPSIS
Sets recording live audio trace for the v366 recording compatibility workflow.
#>
function Set-RecordingLiveAudioTrace {
    param([object[]]$Items)
    $itemsCopy=@($Items)
    $index=[Array]::IndexOf($itemsCopy,'-loglevel')
    if($index -ge 0){$itemsCopy[$index+1]='verbose'}else{$itemsCopy=@('-loglevel','verbose')+$itemsCopy}
    return @('-debug_ts')+$itemsCopy
}

<#
.SYNOPSIS
Validates recording live audio stalled for the v366 recording compatibility workflow.
#>
function Test-RecordingLiveAudioStalled {
    param($Source,$Monitor,[bool]$WaitingForImage,[double]$TimeoutSeconds=10)
    return $Source -and $Source.Type -in @('RTSP','Local') -and $Monitor -and -not $WaitingForImage -and $Monitor.IdleSeconds -gt $TimeoutSeconds
}
