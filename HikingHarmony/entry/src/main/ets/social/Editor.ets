import { BLUE, MUTED, SymbolIcon } from './Common'
import { draftLength, draftLines, replaceDraft } from './Rules'

// Expanded text editing shares the same per-room draft as the inline composer.
@Component
export struct DraftEditor {
  @Prop value:string = ''
  start:number = 0
  end:number = 0
  update:(s:string,from:number,to:number)=>void = () => {}
  close:()=>void = () => {}
  private input:TextAreaController = new TextAreaController()
  private past:string[] = []
  private future:string[] = []
  @State undoable:boolean = false
  @State redoable:boolean = false
  private timer:number = -1
  private alive:boolean = true

  aboutToAppear():void { this.restore(this.start,this.end) }
  aboutToDisappear():void {
    this.alive = false
    clearTimeout(this.timer)
    this.update(this.value,this.start,this.end)
  }
  private restore(from:number,to:number):void {
    this.start = from
    this.end = to
    clearTimeout(this.timer)
    this.timer = setTimeout(() => {
      if (!this.alive) return
      this.getUIContext().getFocusController().requestFocus('chat.full-draft')
      this.input.setTextSelection(from,to)
    },50)
  }
  private write(text:string,at:number=-1):void {
    if (text === this.value) return
    this.past.push(this.value)
    if (this.past.length>80) this.past.shift()
    this.future = []
    this.apply(text,at)
  }
  private apply(text:string,at:number):void {
    this.value = text
    this.undoable = this.past.length > 0
    this.redoable = this.future.length > 0
    if (at >= 0) this.restore(at,at)
    this.update(text,this.start,this.end)
  }
  private undo(redo:boolean):void {
    const before = (redo ? this.future : this.past).pop()
    if (before === undefined) return
    if (redo) this.past.push(this.value)
    else this.future.push(this.value)
    this.apply(before,before.length)
  }

  build() {
    Column() {
      Row({space:12}) {
        Text('收起').fontColor(BLUE).padding(8).onClick(() => this.close())
        Text('编辑消息').layoutWeight(1).fontSize(17).fontWeight(FontWeight.Bold).textAlign(TextAlign.Center)
        Stack() { SymbolIcon({symbol:'undo',tint:this.undoable ? BLUE : MUTED}) }.width(34).height(44)
          .enabled(this.undoable).accessibilityText('撤销').onClick(() => this.undo(false))
        Stack() { SymbolIcon({symbol:'redo',tint:this.redoable ? BLUE : MUTED}) }.width(34).height(44)
          .enabled(this.redoable).accessibilityText('重做').onClick(() => this.undo(true))
      }.width('100%').height(54)
      TextArea({text:this.value,controller:this.input,placeholder:'说点什么…'})
        .fontSize(19).fontColor('#161616').backgroundColor(Color.White).caretColor(BLUE)
        .padding(8).layoutWeight(1).id('chat.full-draft').defaultFocus(true)
        .onTextSelectionChange((start:number,end:number) => { this.start=start; this.end=end })
        .onChange((value:string) => this.write(value))
      Divider().color('#20000000')
      Row() {
        Text('•  ☰').fontSize(21).fontColor(BLUE).height(44).width(50).accessibilityText('插入项目符号')
          .onClick(() => this.write(replaceDraft(this.value,this.start,this.end,'• '),this.start+2))
        Blank()
        Text(draftLines(this.value)+'/8 行　'+draftLength(this.value)+'/500').fontSize(14)
          .fontColor(draftLines(this.value)>8 || draftLength(this.value)>500 ? Color.Red : MUTED)
      }.width('100%')
    }.padding({top:18,left:16,right:16,bottom:16}).width('100%').height('100%').backgroundColor(Color.White)
  }
}
