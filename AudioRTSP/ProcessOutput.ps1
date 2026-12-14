# Consume native process pipes in memory; no diagnostic output is retained or written.
if(-not ('AudioRTSP.ProcessOutput6' -as [type])){
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Threading;
namespace AudioRTSP {

 /// <summary>Represents the process output6 used by the machining monitor workflow.</summary>
 public sealed class ProcessOutput6 : IDisposable {

  /// <summary>Stores the output and error used by this component.</summary>
  readonly StreamReader output,error;

  /// <summary>Stores the output thread and error thread used by this component.</summary>
  readonly Thread outputThread,errorThread;

  /// <summary>Stores the listening and publishing used by this component.</summary>
  public volatile bool Listening,Publishing;

  /// <summary>Initializes the process output6 instance.</summary>
  public ProcessOutput6(StreamReader stdout,StreamReader stderr){
   output=stdout;error=stderr;
   outputThread=new Thread(()=>Read(output));errorThread=new Thread(()=>Read(error));
   outputThread.IsBackground=true;errorThread.IsBackground=true;outputThread.Start();errorThread.Start();
  }

  /// <summary>Reads the operation for this workflow.</summary>
  void Read(StreamReader reader){
   try{string line;while((line=reader.ReadLine())!=null){
    if(line.IndexOf("listener opened",StringComparison.Ordinal)>=0 || line.IndexOf("started with listeners",StringComparison.Ordinal)>=0)Listening=true;
    if(line.IndexOf("is publishing to path",StringComparison.Ordinal)>=0)Publishing=true;
   }}catch(IOException){}catch(ObjectDisposedException){}
  }

  /// <summary>Releases resources owned by this instance.</summary>
  public void Dispose(){
   if(!outputThread.Join(1000)){output.Dispose();outputThread.Join(1000);}
   if(!errorThread.Join(1000)){error.Dispose();errorThread.Join(1000);}
  }
 }
}
'@
}
