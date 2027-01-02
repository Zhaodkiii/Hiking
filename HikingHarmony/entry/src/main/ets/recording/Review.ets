import { Hike, ReviewData, session } from './Session'
import { RoundControl } from './Shared'

function reasons(rating: number): string[] {
  if (rating === 3) return ['拥挤', '停车难', '路况一般', '无卫生间']
  if (rating >= 4) return ['路况好', '风景好', '易停车', '人少', '有卫生间', '适合带狗']
  return ['步道封闭', '私人领地', '路况差', '指引错误', '无卫生间']
}

function toggled(values: string[], value: string): string[] {
  if (values.includes(value)) return values.filter((v: string) => v !== value)
  const opposite = value === '昆虫多' ? '无昆虫' : value === '无昆虫' ? '昆虫多' : ''
  return values.filter((v: string) => v !== opposite).concat([value])
}

@Component
export struct ReviewEditor {
  hike: Hike = new Hike()
  close: (saved: boolean) => void = () => {}
  @State private draft: ReviewData = new ReviewData()
  @State private hint: string = ''
  private timer: number = -1
  private saved: boolean = false

  aboutToAppear(): void {
    const prior = this.hike.draftReview ?? this.hike.review
    if (prior) this.draft = JSON.parse(JSON.stringify(prior)) as ReviewData
  }

  aboutToDisappear(): void {
    clearTimeout(this.timer)
    if (!this.saved) this.persist(false)
  }

  private changed(): void {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.persist(false), 400)
  }

  private persist(save: boolean): void {
    try {
      const current = session.history().find((a: Hike) => a.id === this.hike.id)
      if (!current) throw new Error('活动不存在')
      if (save) {
        this.draft.notes = (this.draft.notes ?? '').trim()
        current.review = this.draft
        current.draftReview = undefined
        current.reviewPending = true
      } else {
        current.draftReview = this.draft
      }
      session.save(current)
      if (save) {
        this.saved = true
        clearTimeout(this.timer)
        this.close(true)
      }
    } catch {
      this.hint = '无法保存，请检查本机存储'
    }
  }

  @Builder
  private choices(label: string, options: string[], selected: string[], pick: (v: string) => void) {
    Column({space: 10}) {
      Text(label).fontWeight(FontWeight.Bold).fontSize(17)
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(options, (choice: string) => {
          Text(choice).fontSize(15).fontWeight(FontWeight.Medium).height(44).borderRadius(9)
            .padding({left: 13, right: 13}).margin({right: 8, bottom: 8})
            .border({width: selected.includes(choice) ? 2 : 1, color: selected.includes(choice) ? '#171F14' : '#D6D7D6'})
            .onClick(() => {
              pick(choice)
              this.changed()
            })
        }, (choice: string) => choice)
      }.width('100%')
    }.alignItems(HorizontalAlign.Start).width('100%')
  }

  build() {
    Column({space: 15}) {
      Row() {
        Column({space: 5}) {
          Text('评价这次徒步').fontSize(27).fontWeight(FontWeight.Bold)
          Text('记录路线体验与沿途见闻').fontColor('#7A7F7B').fontSize(15)
        }.alignItems(HorizontalAlign.Start)
        Blank()
        RoundControl({type:'close', label:'保留草稿并退出', action: () => this.close(false)})
      }.width('100%')
      Scroll() {
        Column({space: 20}) {
          Text('总体评分').fontSize(17).fontWeight(FontWeight.Bold)
          Row() {
            ForEach([1,2,3,4,5], (n: number) => {
              Text(this.draft.rating >= n ? '★' : '☆').fontSize(41).layoutWeight(1)
                .fontColor(this.draft.rating >= n ? '#F6B10C' : '#A2A6A1').textAlign(TextAlign.Center)
                .id('review.rating.' + n).accessibilityText(n + ' 星').onClick(() => {
                  this.draft.rating = n
                  this.draft.reasons = this.draft.reasons.filter((name: string) => reasons(n).includes(name))
                  this.changed()
                })
            })
          }.width('100%')
          if (this.draft.rating > 0) {
            this.choices(['','哪些地方不尽人意？','有哪些地方可以改善？','这次体验怎么样？',
              '你喜欢这条路线的哪些地方？','你喜欢这条路线的哪些地方？'][this.draft.rating],
              reasons(this.draft.rating), this.draft.reasons, (v: string) => {
                this.draft.reasons = toggled(this.draft.reasons, v)
              })
          }
          Text('徒步心得').fontSize(17).fontWeight(FontWeight.Bold)
          TextArea({text: this.draft.notes ?? '', placeholder: '写下路线特色、沿途设施，或出发前值得留意的事。'})
            .height(124).maxLength(4000).backgroundColor('#FFFFFF').border({width: 1, color: '#D7D7D8', radius: 9})
            .onChange((text: string) => {
              this.draft.notes = text
              this.changed()
            })
          this.choices('难度', ['简单','中等','困难','高强度'], [this.draft.difficulty ?? ''], (v: string) => {
            this.draft.difficulty = this.draft.difficulty === v ? undefined : v
          })
          this.choices('步道路况', ['昆虫多','无昆虫','干燥','泥泞','尘土','冰面','积雪','杂草','障碍','空气差','垃圾','有毒植物','野花','维护良好'],
            this.draft.conditions, (v: string) => {
              this.draft.conditions = toggled(this.draft.conditions, v)
            })
          Text('通行与停车').fontSize(17).fontWeight(FontWeight.Bold)
          this.choices('入场要求', ['需许可证','收入场费'], this.draft.access, (v: string) => {
            this.draft.access = toggled(this.draft.access, v)
          })
          this.choices('停车费', ['免费','收费'], [this.draft.parking_cost ?? ''], (v: string) => {
            this.draft.parking_cost = this.draft.parking_cost === v ? undefined : v
          })
          this.choices('停车场规模', ['小型','中型','大型'], [this.draft.parking_size ?? ''], (v: string) => {
            this.draft.parking_size = this.draft.parking_size === v ? undefined : v
          })
        }.width('100%').alignItems(HorizontalAlign.Start)
      }.layoutWeight(1).scrollBar(BarState.Off)
      if (this.hint) {
        Text(this.hint).fontColor('#AC2C23').fontSize(13)
      }
      Button('保存评价').enabled(this.draft.rating >= 1 && this.draft.rating <= 5).width('100%').height(48)
        .fontColor('#171F14').backgroundColor('#91FF6D').onClick(() => this.persist(true))
    }.padding({top: 50, left: 22, right: 22, bottom: 25}).height('100%').width('100%').backgroundColor('#FFFFFF')
  }
}
