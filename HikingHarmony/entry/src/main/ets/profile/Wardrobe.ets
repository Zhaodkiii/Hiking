import { profileScale } from './ProfileMetrics'
import { AnimatorResult, SegmentButton, SegmentButtonOptions, SegmentButtonTextItem, ItemRestriction } from '@kit.ArkUI'
import { preferences } from '@kit.ArkData'
import { api } from '../core/Api'
import { Navigate, PINE, MUTE, INK } from '../core/Theme'
import { WardrobeLayout, rotateByDrag } from './WardrobeLayout'
import { Character, colors, Look, normalized, thumbnails } from './Character'

interface SavedLook { look?: Look }

function key():string { return 'look.' + (api.userId || 'local') }
export function hasPendingLook(context:Context):boolean {
  try {
    return preferences.getPreferencesSync(context,{name:'outfits'}).getSync(key()+'.unsynced',false) === true
  } catch (_) { return false }
}

export function readLook(context: Context): Look {
  try {
    const store = preferences.getPreferencesSync(context, {name:'outfits'})
    const data = store.getSync(key(), '') as string
    return data ? normalized(JSON.parse(data) as Look) : new Look()
  } catch (_) { return new Look() }
}

// The native tab-style segmented control supports dragging across choices,
// keyboard focus and spoken selection. Keep a single source of truth in Look.
@Component
struct AppearanceChoice {
  @Prop unit:number = 1
  @Prop @Watch('reflect') current:number
  field:string = ''
  title:string = ''
  choices:string[] = []
  choose:(index:number) => void = () => {}
  @State @Watch('changed') private indexes:number[] = [0]
  @State private options:SegmentButtonOptions = SegmentButtonOptions.tab({
    buttons:[{text:''},{text:''},{text:''}] as ItemRestriction<SegmentButtonTextItem>,
    fontSize:13,selectedFontSize:13,fontColor:INK,selectedFontColor:INK,
    selectedBackgroundColor:Color.White,backgroundColor:'#EDEDF0',buttonPadding:3
  })
  aboutToAppear():void {
    this.options.fontSize = 13*this.unit
    this.options.selectedFontSize = 13*this.unit
    this.options.buttons.forEach((button,index:number) => { button.text=this.choices[index] })
    this.reflect()
  }
  private reflect():void {
    if (this.indexes[0]!==this.current) this.indexes=[this.current]
  }
  private changed():void {
    const i=this.indexes[0]
    if (i>=0 && i<this.choices.length && i!==this.current) this.choose(i)
  }
  build() {
    Row({space:8}) {
      Text(this.title).fontSize(15*this.unit).fontWeight(FontWeight.Medium)
      SegmentButton({options:this.options,selectedIndexes:$indexes}).layoutWeight(1)
        .id('outfit-'+this.field).accessibilityDescription(this.title)
    }.width('100%')
  }
}

@Component
export struct Wardrobe {
  navigate: Navigate = () => {}
  @State private unit:number = 1
  @State tab: number = 0
  @State look: Look = new Look()
  @State angle: number = 0
  @State working: boolean = false
  @State hint: string = ''
  @State saved:boolean = false
  private disposed:boolean = false
  private dismissTimer:number = -1
  private owner:string = api.userId
  @State panelSpec:WardrobeLayout = new WardrobeLayout(874)
  private contents:Scroller = new Scroller()
  private dragged: number = 0
  private turning?:AnimatorResult
  private changed: boolean = false
  private keys: string[] = ['搭配','外观','装备','特长']
  private styles: string[] = ['远足','摄影','向导','漫游','星巡','越野','雪峰']
  private gear: string[] = ['轻装','相机','登山杖','地图']
  private skills: string[] = ['徒步','摄影','认路','带队','观鸟','露营']
  private hair: string[] = ['卷发','双辫','短发']
  private colorNames:string[] = ['橙','蓝','杏','绿','紫','红']
  private hats: string[] = ['不戴','棒球帽','渔夫帽']
  async aboutToAppear():Promise<void> {
    this.look = readLook(getContext(this))
    this.disposed = false
    if (!api.userId || api.guest) return
    if (hasPendingLook(getContext(this))) {
      this.hint = '当前搭配尚未同步，点保存重试。'
      return
    }
    this.working = true
    try {
      const res = JSON.parse(await api.get('hiking/me/plaza-look/')) as SavedLook
      if (this.disposed || this.owner !== api.userId || this.changed || !res.look) return
      this.look = normalized(res.look)
      // A local cache miss must not turn an already loaded remote look into a sync error.
      try {
        const store = preferences.getPreferencesSync(getContext(this),{name:'outfits'})
        await store.put(key(),JSON.stringify(this.look))
        await store.flush()
      } catch (_) { /* Keep the loaded look in memory until the next save. */ }
    } catch (_) { this.hint = '未能读取云端形象，暂时使用本机搭配。' }
    finally { this.working = false }
  }
  aboutToDisappear():void {
    this.disposed = true
    this.stopTurn()
    clearTimeout(this.dismissTimer)
  }
  private choose(field:string, i:number):void {
    if (this.working || this.disposed) return
    if (field === 'style' || field === 'gear') { this.stopTurn(); this.angle = 0 }
    this.changed = true
    const copy = normalized(this.look)
    if (field === 'gear') copy.gear = i
    if (field === 'hair') copy.hair = i
    if (field === 'coat') copy.coat = i
    if (field === 'hat') copy.hat = i
    if (field === 'skill') copy.skill = i
    this.look = field === 'style' ? new Look(i) : copy
  }
  private stopTurn():void {
    const previous = this.turning
    this.turning = undefined
    previous?.cancel()
  }
  private turn(delta:number):void {
    this.stopTurn()
    const start = this.angle
    const animator=this.getUIContext().createAnimator({
      duration:260,easing:'ease-in-out',delay:0,fill:'forwards',direction:'normal',iterations:1,begin:0,end:1
    })
    this.turning = animator
    animator.onFrame = (progress:number) => {
      if (animator===this.turning) this.angle=(start+progress*delta)%360
    }
    animator.onFinish = () => {
      if (animator!==this.turning) return
      this.angle = (start+delta)%360
      this.turning = undefined
    }
    animator.play()
  }
  private switchTab(i:number):void {
    if (this.tab === i) return
    this.contents.scrollEdge(Edge.Top)
    this.getUIContext().animateTo({duration:170,curve:Curve.EaseOut},() => { this.tab=i })
  }
  private async save():Promise<void> {
    if (this.working || this.disposed || this.owner !== api.userId) return
    this.working = true
    this.hint = ''
    let local = false
    try {
      const name = key()
      const sync = !!api.userId && !api.guest
      const text = JSON.stringify(this.look)
      const store = preferences.getPreferencesSync(getContext(this), {name:'outfits'})
      store.putSync(name,text)
      store.putSync(name+'.unsynced',sync)
      await store.flush()
      local = true
      if (this.disposed || this.owner !== api.userId) return
      if (sync) {
        await api.put('hiking/me/plaza-look/', text)
        if (this.owner !== api.userId || store.getSync(name,'') !== text) return
        await store.delete(name+'.unsynced')
        await store.flush()
      }
      if (this.disposed) return
      this.saved = true
      this.dismissTimer = setTimeout(() => {
        if (!this.disposed && this.owner === api.userId) this.navigate('back','')
      },480)
    } catch (_) {
      this.hint = local ? '已保存在本机，未能同步。请检查网络后重新保存。' : '保存未完成，请重试。'
    } finally { if (!this.saved) this.working = false }
  }
  private equipment(index:number):Look {
    const copy=normalized(this.look)
    copy.gear=index
    return copy
  }

  @Builder
  checkmark() {
    Stack() {
      this.tick(8)
    }.width(12*this.unit).height(12*this.unit).borderRadius(7).backgroundColor(PINE).margin(5*this.unit)
  }

  @Builder
  tick(size:number) {
    Path().commands('M3 12L10 19L21 4').stroke(Color.White).strokeWidth('3.5px').fill(Color.Transparent)
      .strokeLineCap(LineCapStyle.Round).strokeLineJoin(LineJoinStyle.Round)
      .width('24px').height('24px').scale({x:vp2px(size*this.unit)/24,y:vp2px(size*this.unit)/24})
  }

  @Builder
  rotationButton(left:boolean) {
    Button({type:ButtonType.Circle}) {
      Path().commands('M9 3L3 9L9 15M3 9H14C22 9 23 21 14 21H10').stroke(Color.White)
        .strokeLineCap(LineCapStyle.Round).strokeLineJoin(LineJoinStyle.Round).strokeWidth('2.5px').fill(Color.Transparent)
        .width('24px').height('24px').scale({x:(left ? 1 : -1)*vp2px(18*this.unit)/24,y:vp2px(18*this.unit)/24})
        .shadow({radius:2,color:'#77000000',offsetY:1})
    }.accessibilityText(left ? '向左旋转' : '向右旋转').backgroundColor(Color.Transparent).width(44).height(44)
      .onClick(() => this.turn(left ? -45 : 45))
  }

  @Builder
  tile(i:number,label:string,outfit:boolean,checked:boolean) {
    Column({space:7*this.unit}) {
      Stack({alignContent:Alignment.TopEnd}) {
        if (outfit) {
          Image(thumbnails[i]).width('100%').height('100%').padding(2).objectFit(ImageFit.Contain)
        } else {
          Character({look:this.equipment(i),thumbnail:true,yaw:-5.71}).width('100%').height('100%')
            .hitTestBehavior(HitTestMode.None)
        }
        if (checked) { this.checkmark() }
      }.width('100%').aspectRatio(outfit ? 0.92 : 0.78).backgroundColor('#EDEDEF')
        .border({width:checked ? 1.5 : 0,color:PINE}).borderRadius(16).clip(true)
      Text(label).fontSize(15*this.unit).fontWeight(FontWeight.Medium).maxLines(1)
    }.width('100%').id((outfit ? 'wardrobe-style-' : 'wardrobe-gear-')+i)
      .accessibilityText(label+(checked ? '，已选择' : '')).onClick(() => this.choose(outfit ? 'style' : 'gear',i))
  }

  build() {
    Stack({alignContent:Alignment.Top}) {
      Image($r('app.media.meadow')).width('100%').height(this.panelSpec.viewer+30).objectFit(ImageFit.Fill)
      Column() {
        Row() {
          Button({type:ButtonType.Circle}) {
            Path().commands('M16 4L8 12L16 20').stroke('#055436').strokeWidth('3.6px')
              .strokeLineCap(LineCapStyle.Round).strokeLineJoin(LineJoinStyle.Round).fill(Color.Transparent)
              .width('24px').height('24px').scale({x:vp2px(22*this.unit)/24,y:vp2px(22*this.unit)/24})
          }.backgroundColor(Color.Transparent).width(44*this.unit).height(44*this.unit).accessibilityText('返回')
            .onClick(() => this.navigate('back',''))
          Text('徒步形象').fontSize(17*this.unit).fontWeight(FontWeight.Medium).layoutWeight(1).textAlign(TextAlign.Center).padding({left:14*this.unit})
          Button('保存').backgroundColor(Color.Transparent).fontColor('#055436').fontWeight(FontWeight.Medium).fontSize(17*this.unit).padding({left:3,right:3}).width(58*this.unit).enabled(!this.working)
            .onClick(() => this.save())
        }.height((this.panelSpec.compact ? 36 : 44)*this.unit).width('100%').padding({left:10*this.unit,right:10*this.unit})
        Stack({alignContent:Alignment.Bottom}) {
          Ellipse().width(this.panelSpec.viewer*0.315).height(this.panelSpec.viewer*0.052)
            .fill('#36000000').blur(5).margin({bottom:this.panelSpec.viewer*0.069})
          Character({look:this.look,yaw:this.angle-4.584,nod:this.saved,detail:true}).height('100%').width('100%')
            .accessibilityText('形象预览，左右拖动旋转').id('wardrobe-preview')
            .gesture(PanGesture({direction:PanDirection.Horizontal}).onActionStart(() => { this.stopTurn(); this.dragged = this.angle })
              .onActionUpdate((e:GestureEvent) => { this.angle = rotateByDrag(this.dragged,e.offsetX) }))
          Stack({alignContent:Alignment.Top}) {
            Character({look:this.look,portrait:true,yaw:0}).width('100%').height('100%')
          }.width(this.panelSpec.avatar*this.unit).height(this.panelSpec.avatar*this.unit).clip(true).backgroundColor('#BFE9D5').borderRadius(36)
            .border({color:Color.White,width:2}).position({right:20*this.unit,top:10*this.unit})
            .shadow({radius:5,color:'#20000000',offsetY:2}).hitTestBehavior(HitTestMode.None)
            .accessibilityText('未设置照片时的头像预览')
          Row() {
            this.rotationButton(true)
            Blank()
            this.rotationButton(false)
          }.width('80%').constraintSize({maxWidth:this.panelSpec.viewer*0.60}).margin({bottom:this.panelSpec.viewer*0.105}).hitTestBehavior(HitTestMode.Transparent)
        }.layoutWeight(1).width('100%')
        Column() {
          Stack({alignContent:Alignment.BottomStart}) {
            Row() {
              ForEach(this.keys,(label:string,i:number) => {
                Text(label).layoutWeight(1).height(54*this.unit).textAlign(TextAlign.Center).fontSize(17*this.unit)
                  .fontWeight(FontWeight.Medium).fontColor(i === this.tab ? PINE : '#87878D')
                  .id('outfit-'+i).accessibilityText(label+(i===this.tab ? '，已选择' : '')).onClick(() => this.switchTab(i))
              })
            }.width('100%')
            Stack() { Column().width(34*this.unit).height(3*this.unit).borderRadius(2).backgroundColor(PINE) }
              .width('25%').translate({x:(100*this.tab)+'%'}).hitTestBehavior(HitTestMode.None)
          }.width('100%')
          Divider().color('#E4E4E8').strokeWidth(0.65)
          Scroll(this.contents) {
            Column({space:16*this.unit}) {
              if (this.tab === 0 || this.tab === 2) {
                GridRow({columns:4,gutter:{x:9*this.unit,y:12*this.unit}}) {
                  ForEach(this.tab === 0 ? this.styles : this.gear,(label:string,i:number) => {
                    GridCol() {
                      this.tile(i,label,this.tab === 0,i === (this.tab === 0 ? this.look.style : this.look.gear))
                    }
                  },(label:string,i:number) => this.tab===0 ?
                    label+'-'+String(i===this.look.style) : label+'-'+JSON.stringify(this.look))
                }
              }
              if (this.tab < 2) {
                Row({space:3}) {
                  Text('外套').fontSize(15*this.unit).fontWeight(FontWeight.Medium)
                  ForEach(colors,(color:string,i:number) => {
                    Stack() {
                      Circle().width(32*this.unit).height(32*this.unit).fill(color)
                      if (i === this.look.coat) { this.tick(17) }
                    }.layoutWeight(1).height(44*this.unit).id('wardrobe-coat-'+i)
                      .accessibilityText(this.colorNames[i]+(i === this.look.coat ? '，已选择' : ''))
                      .onClick(() => this.choose('coat',i))
                  })
                }.width('100%')
              }
              if (this.tab === 1) {
                AppearanceChoice({unit:this.unit,field:'hair',title:'头发',choices:this.hair,current:this.look.hair,
                  choose:(i:number) => this.choose('hair',i)}).enabled(!this.working)
                AppearanceChoice({unit:this.unit,field:'hat',title:'帽子',choices:this.hats,current:this.look.hat,
                  choose:(i:number) => this.choose('hat',i)}).enabled(!this.working)
              } else if (this.tab === 3) {
                GridRow({columns:3,gutter:{x:8*this.unit,y:12*this.unit}}) {
                  ForEach(this.skills,(label:string,i:number) => {
                    GridCol() {
                      Text(label).fontSize(17*this.unit).fontColor(i === this.look.skill ? Color.White : INK)
                        .textAlign(TextAlign.Center).width('100%').height(46*this.unit).borderRadius(23*this.unit)
                        .backgroundColor(i === this.look.skill ? PINE : '#F2F2F4')
                        .accessibilityText(label+(i===this.look.skill ? '，已选择' : '')).id('wardrobe-skill-'+i).onClick(() => this.choose('skill',i))
                    }
                  },(label:string,i:number) => label+'-'+String(i===this.look.skill))
                }
                Text(api.userId && !api.guest ? '公开主页开启时，其他人可在公开单人出行和队伍中看到你的形象与特长。' : '当前形象保存在本机。')
                  .fontSize(13*this.unit).lineHeight(17*this.unit).fontColor(MUTE)
              }
              if (this.hint) { Text(this.hint).fontColor(PINE) }
            }.padding({top:16*this.unit,bottom:40}).alignItems(HorizontalAlign.Start)
          }.layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
        }.height(this.panelSpec.panel).width('100%').padding({left:18*this.unit,right:18*this.unit,top:6*this.unit})
        .backgroundColor(Color.White).borderRadius({topLeft:28*this.unit,topRight:28*this.unit})
      }.padding({top:this.panelSpec.top}).width('100%').height('100%')
    }.width('100%').height('100%').onAreaChange((_old:Area,next:Area) => {
      this.unit = profileScale(Number(next.width))
      const height = Number(next.height)
      if (height > 0 && Math.abs(height - this.panelSpec.viewer - this.panelSpec.panel)>0.5) {
        this.panelSpec = new WardrobeLayout(height)
      }
    })
  }
}
