import { api } from '../core/Api'
import { SymbolIcon } from '../social/Common'
import { ink, secondary } from './Components'
import { Place, Point, Trail, distance, duration, fit, level, paths, projectX, projectY, tint } from './Models'

interface Thumb { file_id:string, url:string }
interface Links { files:Thumb[] }
interface ThumbRequest { file_ids:string[] }

@Component
export struct FieldIcon {
  @Prop symbol:string = 'route'
  @Prop side:number = 22
  @Prop color:string = ink
  private vector():string {
    switch (this.symbol) {
      case 'map': return 'M2 5L9 2L16 5L22 2V19L16 22L9 19L2 22ZM9 2V19M16 5V22'
      case 'scope':return 'M4 12A8 8 0 1 0 20 12A8 8 0 1 0 4 12M12 1V6M12 18V23M1 12H6M18 12H23M10 12A2 2 0 1 0 14 12A2 2 0 1 0 10 12'
      case 'hide':return 'M2 2L22 22M7 6Q4 7 1 12Q7 21 16 18M11 5Q18 4 23 12Q22 14 20 15M9 9A4 4 0 0 0 15 15M13 8Q16 9 16 11'
      case 'walk':return 'M12 4A2 2 0 1 0 16 4A2 2 0 1 0 12 4M11 8L9 14L14 17L15 22M9 14L7 18L3 21M11 8L15 12H20M19 9L21 22M8 6L5 7L4 13H6Z'
      case 'next':return 'M8 4L16 12L8 20'
      case 'hand':return 'M2 6H18M15 3L18 6L15 9M12 14V11Q10 9 9 11V17L6 15Q4 15 5 17L9 22H17L19 16Q18 13 12 14'
      default:return 'M16 4A2 2 0 1 0 20 4A2 2 0 1 0 16 4M16 4H8C1 4 1 12 8 12H16C23 12 23 20 16 20H8M4 20A2 2 0 1 0 8 20A2 2 0 1 0 4 20'
    }
  }
  build() {
    Stack() {
      Path().commands(this.vector()).stroke(this.color).fill(Color.Transparent).strokeWidth('1.8px')
        .strokeLineCap(LineCapStyle.Round).strokeLineJoin(LineJoinStyle.Round)
        .width('24px').height('24px').scale({x:vp2px(this.side)/24,y:vp2px(this.side)/24})
    }.width(this.side).height(this.side)
  }
}

@Component
struct LiveCover {
  @Prop route:Trail
  @Prop place:Place
  @Prop index:number = 0
  @State private url:string = ''
  private alive:boolean = false
  private canvas:CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true))

  aboutToAppear():void { this.alive=true; this.load() }
  aboutToDisappear():void { this.alive=false }
  private async load():Promise<void> {
    const id = this.route.photos?.[0]?.thumbnail_file_id ??
      this.route.waypoints?.find(w=>!!w.photos?.[0]?.thumbnail_file_id)?.photos?.[0]?.thumbnail_file_id
    let url = ''
    if (id) {
      try {
        const body:ThumbRequest={file_ids:[id]}
        const page=JSON.parse(await api.post('hiking/route-versions/'+this.route.version_id+
          '/file-links/',JSON.stringify(body))) as Links
        url=page.files.find((file:Thumb)=>file.file_id===id)?.url || ''
      } catch (_) {}
    }
    const photos=this.place.guide?.photos || []
    if (!url) url=photos[this.index] || photos[0] || this.place.cover_photo_url || ''
    if (this.alive && url.startsWith('https://')) this.url=url
  }
  private trace():void {
    const lines=paths([this.route])
    const frame=fit(lines,undefined,60,60)
    const c=this.canvas
    c.lineJoin='round'
    c.lineCap='round'
    lines.forEach(line=>{
      c.beginPath()
      line.points.forEach((p:Point,i:number)=>{
        const x=42+(projectX(p.lon)-projectX(frame.lon))*frame.scale()
        const y=44+(projectY(p.lat)-projectY(frame.lat))*frame.scale()
        if (i===0) c.moveTo(x,y)
        else c.lineTo(x,y)
      })
      c.lineWidth=4
      c.strokeStyle='#FFFFFF'
      c.stroke()
      c.lineWidth=2.4
      c.strokeStyle=tint(this.index)
      c.stroke()
    })
  }
  build() {
    Stack() {
      Canvas(this.canvas).width(84).height(88).onReady(()=>this.trace())
      if (this.url) {
        Image(this.url).width(84).height(88).objectFit(ImageFit.Cover).onError(()=>{this.url=''})
      }
    }.width(84).height(88).backgroundColor('#DCEBDB').borderRadius(14).clip(true)
  }
}

@Component
export struct LiveCards {
  @Prop routes:Trail[] = []
  @Prop place:Place
  @Prop current:number = 0
  @State private widthVp:number = 390
  select:(index:number)=>void = ()=>{}
  open:(route:Trail)=>void = ()=>{}
  expand:()=>void = ()=>{}

  private sideInset():number { return Math.max(this.routes.length ? 17 : 6,(this.widthVp-480)/2) }
  private activate(page:number):void {
    if (this.current!==page) this.select(page)
    else if (page===0) { if (this.routes.length) this.expand() }
    else if (this.routes[page-1]) this.open(this.routes[page-1])
  }
  private metrics(t:Trail):string {
    const items:string[]=[]
    if (t.estimated_duration_s) items.push(duration(t.estimated_duration_s).trim().replace(/ /g,''))
    items.push(distance(t)+' km')
    if (typeof t.ascent_m==='number') items.push('↑'+Math.round(t.ascent_m)+' m')
    return items.join(' · ')
  }

  @Builder
  private overview() {
    Stack() {
      Row({space:14}) {
        Stack() {
          FieldIcon({symbol:this.routes.length ? 'route' : 'map',side:36,color:'#00634D'})
        }.width(80).height(84).borderRadius(16).backgroundColor('#DBF0D9')
        Column({space:6}) {
          Text(this.routes.length?'全部线路':'暂无公开线路').fontSize(20).fontWeight(FontWeight.Bold).maxLines(1)
          Text(this.routes.length?this.routes.length+' 条线路':'仍可浏览地图').fontSize(15).fontColor('#696970')
          if (this.routes.length) {
            Row({space:6}) {
              FieldIcon({symbol:'hand',side:14,color:secondary})
              Text('横滑选择线路').fontSize(12).fontColor(secondary)
            }
          }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.width('100%').height(108).padding({left:12,right:12}).backgroundColor('#F5FFFFFF').borderRadius(22)
        .border({width:0.5,color:'#12000000'}).shadow({radius:4,color:'#1F000000',offsetY:2})
        .onClick(()=>this.activate(0)).id('live.overview')
    }.width('100%').height(116)
  }

  @Builder
  private card(t:Trail,index:number) {
    Stack() {
      Row({space:12}) {
        LiveCover({route:t,place:this.place,index:index})
        Column({space:7}) {
          Row() {
            Text(t.title).fontSize(17).fontWeight(FontWeight.Bold).maxLines(1)
              .textOverflow({overflow:TextOverflow.Ellipsis}).layoutWeight(1)
            FieldIcon({symbol:'next',side:14,color:'#88888E'})
          }.width('100%')
          Text(this.metrics(t)).fontSize(15).minFontSize(10.5).maxFontSize(15).maxLines(1).fontColor('#606067')
          Row({space:6}) {
            if (level(t)) {
              Text(level(t)).fontSize(12).fontWeight(FontWeight.Bold).fontColor(Color.White)
                .backgroundColor('#00634D').borderRadius(14).padding({left:8,right:8,top:3,bottom:3})
            }
            Text(t.demo ? '示意线路' : t.coverage!=='complete' ? '部分线路' : '').fontSize(12)
              .maxLines(1).fontColor(secondary).layoutWeight(1)
            Text((index+1)+' / '+this.routes.length).fontSize(12).fontColor(secondary)
          }.width('100%')
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.width('100%').height(108).padding({left:12,right:12}).backgroundColor('#F5FFFFFF').borderRadius(22)
        .border({width:0.5,color:'#12000000'}).shadow({radius:4,color:'#1F000000',offsetY:2})
        .onClick(()=>this.activate(index+1)).id('live.route.'+index).accessibilityDescription('打开线路详情')
    }.width('100%').height(116)
  }

  build() {
    Stack({alignContent:Alignment.Top}) {
      Swiper() {
        this.overview()
        ForEach(this.routes,(t:Trail,i:number)=>{this.card(t,i)},(t:Trail)=>t.version_id)
      }.index(this.current).loop(false).autoPlay(false).indicator(false).cachedCount(1).itemSpace(10)
        .prevMargin(this.sideInset()).nextMargin(this.sideInset()).duration(290).disableSwipe(!this.routes.length)
        .onChange((index:number)=>{ if (index!==this.current) this.select(index) })
        .width('100%').height(116)
      if (this.routes.length) {
        Stack() {
          Row().width(36).height(5).borderRadius(3).backgroundColor('#73777780')
        }.width(76).height(36).offset({y:-7}).onClick(this.expand)
          .accessibilityText('线路列表').id('live.expandRoutes')
      }
    }.height(116).width('100%').id('live.routes')
      .onAreaChange((_old:Area,size:Area)=>{this.widthVp=Number(size.width)})
      .parallelGesture(PanGesture({direction:PanDirection.Vertical,distance:16})
        .onActionEnd((e:GestureEvent)=>{
          if (this.routes.length && -e.offsetY>34 && -e.offsetY>Math.abs(e.offsetX)*1.5) this.expand()
        }))
  }
}
