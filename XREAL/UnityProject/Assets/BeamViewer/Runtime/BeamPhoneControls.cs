using System.Collections;
using System.Linq;
using UnityEngine;
using UnityEngine.UI;
using Unity.XR.XREAL;

namespace BeamViewer
{
    // Attach only to the Beam Pro display. The eyewear keeps an unobstructed scene.
    public sealed class BeamPhoneControls : MonoBehaviour
    {
        PanoramaViewer viewer;
        RectTransform panel;
        Text state, ip, code, detail, hint;
        Button accept, dismiss, align, retry, stop, edge;
        readonly Button[] widths=new Button[3];
        Text edgeLabel;
        Font font;
        static readonly Color teal=new Color(.32f,.94f,.83f);
        static readonly Color slate=new Color(.55f,.67f,.78f);
        public void Initialize(PanoramaViewer target){viewer=target;}

        IEnumerator Start(){
            font=Resources.Load<Font>("BeamViewer/NotoSansSC")??Resources.GetBuiltinResource<Font>("LegacyRuntime.ttf");
            Canvas canvas=null;
            while(!canvas){
                var c=FindFirstObjectByType<XREALVirtualController>();
                if(c)canvas=c.GetComponentsInChildren<Canvas>(true).FirstOrDefault(x=>x.isRootCanvas);
                if(!canvas)yield return new WaitForSecondsRealtime(.25f);
            }
            panel=Rect(canvas.transform,"拼装同看",.025f,.46f,.975f,.984f);
            panel.gameObject.AddComponent<Image>().color=new Color(.035f,.067f,.11f,.99f);
            Label(panel,"拼装同看",.055f,.847f,.56f,.958f,46,Color.white);
            state=Label(panel,"",.5f,.85f,.945f,.95f,29,teal,TextAnchor.MiddleRight);
            Rect(panel,"line",.055f,.82f,.945f,.824f).gameObject.AddComponent<Image>().color=new Color(.17f,.24f,.29f);
            detail=Label(panel,"",.055f,.655f,.945f,.79f,39,Color.white);
            ip=Label(panel,"",.055f,.548f,.945f,.662f,33,slate);
            code=Label(panel,"",.055f,.410f,.71f,.548f,52,teal);
            hint=Label(panel,"",.055f,.292f,.945f,.409f,25,slate);
            accept=Action("允许连接",.055f,.625f,true,viewer.Allow);
            dismiss=Action("拒绝",.65f,.945f,false,viewer.Reject);
            align=Action("对齐 Vision Pro",.055f,.624f,true,viewer.Recenter);
            retry=Action("重试连接",.055f,.624f,true,viewer.Restart);
            stop=Action("停止接收",.65f,.945f,false,viewer.Stop);
            widths[0]=ViewButton("原生",.055f,.26f,()=>viewer.SetViewWidth(ViewWidth.Native));
            widths[1]=ViewButton("广角",.277f,.482f,()=>viewer.SetViewWidth(ViewWidth.Wide));
            widths[2]=ViewButton("全览",.499f,.704f,()=>viewer.SetViewWidth(ViewWidth.Overview));
            edge=ViewButton("测边界",.733f,.945f,viewer.ToggleBoundary);
            edgeLabel=edge.GetComponentInChildren<Text>();
            while(panel){Refresh();yield return new WaitForSecondsRealtime(.18f);}
        }

        void Refresh(){
            bool waiting=viewer.Pending!="";
            bool up=viewer.Status=="已连接";
            state.text=viewer.Status;
            detail.text=waiting?"核对发送端地址":up?viewer.SceneTitle:viewer.Discoverable?
                "Beam Pro  "+viewer.DeviceId:"在 Vision Pro 中点「Beam」";
            ip.text=waiting?("来自  "+viewer.Pending):up?"观察位置同步    /    转头独立":viewer.Address==""?"连接到同一 Wi-Fi":"地址    "+viewer.Address;
            string p=viewer.Pin;
            code.gameObject.SetActive(!up);
            code.text=!up && p.Length==12?p.Substring(0,4)+"  "+p.Substring(4,4)+"  "+p.Substring(8):"—   —   —";
            code.rectTransform.anchorMax=new Vector2(waiting ? .945f : .71f,.548f);
            edge.gameObject.SetActive(!waiting);
            edgeLabel.text=viewer.CheckingBoundary?"收起":"测边界";
            for(int i=0;i<widths.Length;i++){
                widths[i].gameObject.SetActive(up && !waiting);
                widths[i].image.color=(int)viewer.Width==i ? new Color(.04f,.53f,.49f) : new Color(.115f,.19f,.27f);
            }
            if(up)ip.text="只读观看    ·    站位同步    /    转头独立";
            hint.text=waiting?"首次连接请核对两端配对码，再允许连接。":up?"面朝你想设为正前方的方向，再点对齐。":
                viewer.Discoverable?"在 Vision Pro 点「Beam」，选择上方设备。":"可在 Vision Pro 中手动输入地址和配对码。";
            if(!waiting && viewer.CheckingBoundary)hint.text=viewer.ViewInfo+"    ·    8 秒后收起";
            else if(up)hint.text=viewer.Width==ViewWidth.Native?"原生比例，适合看细节。需要对齐时点下方按钮。":
                viewer.Width==ViewWidth.Wide?"广角  ·  同距离多看 20%，点原生恢复。":"全览  ·  同距离多看 40%，看细节可切回原生。";
            accept.gameObject.SetActive(waiting);dismiss.gameObject.SetActive(waiting);
            retry.gameObject.SetActive(!up&&!waiting);align.gameObject.SetActive(up&&!waiting);
            align.interactable=viewer.HasScene;
            stop.gameObject.SetActive(!waiting);
        }
        static RectTransform Rect(Transform parent,string name,float x,float y,float x2,float y2){
            var r=new GameObject(name,typeof(RectTransform)).GetComponent<RectTransform>();
            r.SetParent(parent,false);r.anchorMin=new Vector2(x,y);r.anchorMax=new Vector2(x2,y2);
            r.offsetMin=r.offsetMax=Vector2.zero;return r;
        }
        Text Label(Transform parent,string value,float x,float y,float x2,float y2,int size,Color color,
            TextAnchor anchor=TextAnchor.MiddleLeft){
            var label=Rect(parent,"Label",x,y,x2,y2).gameObject.AddComponent<Text>();
            label.font=font;label.color=color;label.text=value;label.fontSize=size;label.alignment=anchor;
            label.resizeTextForBestFit=true;label.resizeTextMinSize=14;label.resizeTextMaxSize=size;
            label.raycastTarget=false;label.supportRichText=false;return label;
        }
        Button ViewButton(string title,float x,float x2,UnityEngine.Events.UnityAction action)
            => Action(title,x,x2,false,action,.417f,.537f);
        Button Action(string title,float x,float x2,bool primary,UnityEngine.Events.UnityAction action,
                      float y=.064f,float y2=.24f){
            var rect=Rect(panel,title,x,y,x2,y2);
            var image=rect.gameObject.AddComponent<Image>();
            image.color=primary?new Color(.04f,.53f,.49f):new Color(.115f,.19f,.27f);
            var button=rect.gameObject.AddComponent<Button>();button.targetGraphic=image;
            button.onClick.AddListener(action);
            Label(rect,title,.05f,.12f,.95f,.88f,34,Color.white,TextAnchor.MiddleCenter);
            return button;
        }
        void OnDestroy(){if(panel)Destroy(panel.gameObject);}
    }
}
