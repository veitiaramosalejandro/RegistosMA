# Hit-test the native drop-down list to show help for the hovered option.
if(-not ('MachiningMonitor.ContextEnumComboBox' -as [type])) {
 Add-Type -ReferencedAssemblies System.Windows.Forms,System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;
namespace MachiningMonitor {

 /// <summary>Represents the context enum combo box used by the machining monitor workflow.</summary>
 public sealed class ContextEnumComboBox : ComboBox {

  /// <summary>Represents the rect used by the machining monitor workflow.</summary>
  [StructLayout(LayoutKind.Sequential)] private struct Rect { 

  /// <summary>Stores the left and top and right and bottom used by this component.</summary>
  public int Left,Top,Right,Bottom; }

  /// <summary>Represents the combo info used by the machining monitor workflow.</summary>
  [StructLayout(LayoutKind.Sequential)] private struct ComboInfo {

   /// <summary>Stores the size used by this component.</summary>
   public int Size; 

   /// <summary>Stores the item and button used by this component.</summary>
   public Rect Item,Button; 

   /// <summary>Stores the button state used by this component.</summary>
   public int ButtonState;

   /// <summary>Stores the combo and edit and list used by this component.</summary>
   public IntPtr Combo,Edit,List;
  }

  /// <summary>Gets combo box info for this workflow.</summary>
  [DllImport("user32.dll")] private static extern bool GetComboBoxInfo(IntPtr h,ref ComboInfo info);

  /// <summary>Gets window rect for this workflow.</summary>
  [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr h,out Rect rect);

  /// <summary>Sends the operation for this workflow.</summary>
  [DllImport("user32.dll",EntryPoint="SendMessageW")] private static extern IntPtr Send(IntPtr h,int msg,IntPtr w,IntPtr l);

  /// <summary>Stores the hover timer used by this component.</summary>
  private readonly Timer hoverTimer = new Timer();

  /// <summary>Stores the option tip used by this component.</summary>
  private readonly ToolTip optionTip = new ToolTip();

  /// <summary>Stores the hovered used by this component.</summary>
  private int hovered = -1;

  /// <summary>Gets or sets the option descriptions.</summary>
  public string[] OptionDescriptions { get; set; }

  /// <summary>Gets the hovered option index.</summary>
  public int HoveredOptionIndex { get { return hovered; } }

  /// <summary>Gets or sets the visible option description.</summary>
  public string VisibleOptionDescription { get; private set; }

  /// <summary>Initializes the context enum combo box instance.</summary>
  public ContextEnumComboBox() {
   hoverTimer.Interval=100;
   hoverTimer.Tick += delegate { UpdateOptionHover(); };
   optionTip.ShowAlways=true;
   optionTip.AutoPopDelay=15000;
  }

  /// <summary>Performs on drop down for this workflow.</summary>
  protected override void OnDropDown(EventArgs e) {
   ClearOptionTip(); base.OnDropDown(e); hoverTimer.Start();
  }

  /// <summary>Performs on drop down closed for this workflow.</summary>
  protected override void OnDropDownClosed(EventArgs e) {
   hoverTimer.Stop(); ClearOptionTip(); base.OnDropDownClosed(e);
  }

  /// <summary>Performs clear option tip for this workflow.</summary>
  private void ClearOptionTip() {
   optionTip.Hide(this); hovered=-1; VisibleOptionDescription=null;
  }
  // Polling also detects scrolling while the pointer stays over the list.

  /// <summary>Updates option hover for this workflow.</summary>
  public void UpdateOptionHover() { UpdateOptionHoverAt(Cursor.Position); }

  /// <summary>Updates option hover at for this workflow.</summary>
  public void UpdateOptionHoverAt(Point p) {
   if(IsDisposed || !DroppedDown) { ClearOptionTip(); return; }
   ComboInfo info=new ComboInfo(); info.Size=Marshal.SizeOf(typeof(ComboInfo));
   Rect r;
   if(!GetComboBoxInfo(Handle,ref info) || !GetWindowRect(info.List,out r)) { ClearOptionTip(); return; }
   if(p.X<r.Left || p.X>=r.Right || p.Y<r.Top || p.Y>=r.Bottom) { ClearOptionTip(); return; }
   int x=p.X-r.Left,y=p.Y-r.Top;
   long hit=Send(info.List,0x01a9,IntPtr.Zero,new IntPtr((y<<16)|(x&0xffff))).ToInt64();
   int index=(int)(hit&0xffff);
   if((hit&0xffff0000)!=0 || index>=Items.Count) { ClearOptionTip(); return; }
   if(hovered==index) return;
   ClearOptionTip(); hovered=index;
   if(OptionDescriptions==null || index>=OptionDescriptions.Length || String.IsNullOrEmpty(OptionDescriptions[index])) return;
   VisibleOptionDescription=OptionDescriptions[index];
   Point anchor=PointToClient(new Point(p.X+18,p.Y+22));
   optionTip.Show(Wrap(VisibleOptionDescription),this,anchor,15000);
  }

  /// <summary>Performs wrap for this workflow.</summary>
  private static string Wrap(string text) {
   string result="";
   while(text.Length>70) {
    int split=text.LastIndexOf(' ',70); if(split<=0) split=70;
    result+=text.Substring(0,split).TrimEnd()+Environment.NewLine;
    text=text.Substring(split).TrimStart();
   }
   return result+text;
  }

  /// <summary>Releases resources owned by this instance.</summary>
  protected override void Dispose(bool disposing) {
   if(disposing) { hoverTimer.Stop(); hoverTimer.Dispose(); optionTip.Dispose(); }
   base.Dispose(disposing);
  }
 }
}
'@
}
