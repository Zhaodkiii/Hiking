// Keep order and dial codes aligned with iOS Core/UI/PhoneNumber/PhoneRegions.swift.
export interface Region { country:string, dial:string, name:string }
export const regions:Region[] = [
  {country:'CN',dial:'+86',name:'🇨🇳  中国大陆'},
  {country:'HK',dial:'+852',name:'🇭🇰  中国香港'},
  {country:'TW',dial:'+886',name:'🇹🇼  中国台湾'},
  {country:'JP',dial:'+81',name:'🇯🇵  日本'},
  {country:'KR',dial:'+82',name:'🇰🇷  韩国'},
  {country:'MO',dial:'+853',name:'🇲🇴  中国澳门'},
  {country:'SG',dial:'+65',name:'🇸🇬  新加坡'},
  {country:'MY',dial:'+60',name:'🇲🇾  马来西亚'},
  {country:'TH',dial:'+66',name:'🇹🇭  泰国'},
  {country:'ID',dial:'+62',name:'🇮🇩  印度尼西亚'},
  {country:'PH',dial:'+63',name:'🇵🇭  菲律宾'},
  {country:'VN',dial:'+84',name:'🇻🇳  越南'},
  {country:'US',dial:'+1',name:'🇺🇸  美国'},
  {country:'CA',dial:'+1',name:'🇨🇦  加拿大'},
  {country:'GB',dial:'+44',name:'🇬🇧  英国'},
  {country:'DE',dial:'+49',name:'🇩🇪  德国'},
  {country:'FR',dial:'+33',name:'🇫🇷  法国'},
  {country:'IT',dial:'+39',name:'🇮🇹  意大利'},
  {country:'ES',dial:'+34',name:'🇪🇸  西班牙'},
  {country:'PT',dial:'+351',name:'🇵🇹  葡萄牙'},
  {country:'RU',dial:'+7',name:'🇷🇺  俄罗斯'},
  {country:'AU',dial:'+61',name:'🇦🇺  澳大利亚'},
  {country:'NZ',dial:'+64',name:'🇳🇿  新西兰'},
  {country:'IN',dial:'+91',name:'🇮🇳  印度'},
  {country:'AE',dial:'+971',name:'🇦🇪  阿联酋'},
  {country:'SA',dial:'+966',name:'🇸🇦  沙特阿拉伯'},
  {country:'IL',dial:'+972',name:'🇮🇱  以色列'},
  {country:'CH',dial:'+41',name:'🇨🇭  瑞士'},
  {country:'SE',dial:'+46',name:'🇸🇪  瑞典'},
  {country:'NO',dial:'+47',name:'🇳🇴  挪威'},
  {country:'DK',dial:'+45',name:'🇩🇰  丹麦'},
  {country:'IE',dial:'+353',name:'🇮🇪  爱尔兰'},
]
export class Phone {
  dial:string
  number:string
  constructor(dial:string, number:string) {
    this.dial = dial
    this.number = number
  }
}

const ordered:Region[] = regions.slice().sort((a:Region,b:Region) => b.dial.length-a.dial.length)

// Keep partial prefixes intact while typing. Never prepend a second code to a pasted E.164 number.
export function parsePhone(raw:string, dial:string):Phone {
  const compact = raw.trim().replace(/[\s()\-]/g,'')
  const international = compact.startsWith('+') || compact.startsWith('00')
  const digits = compact.replace(/^(\+|00)/,'').replace(/\D/g,'')
  const match = ordered.find((r:Region) => digits.startsWith(r.dial.slice(1)))
  if (match && (digits.length>11 || (international && digits.length>=match.dial.length+5))) {
    return new Phone(match.dial,digits.slice(match.dial.length-1))
  }
  return new Phone(dial,international ? compact : digits)
}

export function validLogin(kind:string, input:string, dial:string):boolean {
  if (kind === 'email') {
    const mail = input.trim()
    return mail.length<=254 && /^[^@\s]+@[^@\s.]+(?:\.[^@\s.]+)+$/.test(mail)
  }
  return /^[0-9]{6,15}$/.test(input) && !input.startsWith('00') && input.length+dial.length<=16
}

export function maskedLogin(kind:string, input:string, dial:string):string {
  if (kind === 'email') {
    const parts = input.trim().toLowerCase().split('@')
    return parts.length === 2 ? parts[0].slice(0,1)+'***@'+parts[1] : '***'
  }
  return dial+' '+input.slice(0,3)+'****'+input.slice(input.length>=11 ? -4 : -2)
}
