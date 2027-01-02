// Source: HikingApp/Features/Plaza/TrailActing.swift, same eight-beat timeline.
// Columns: beat, pitch, yaw, roll, shift, bend, smile, brow.
const scores:number[][][] = [
  [
    [0,-3,12,-3,0.24,0.12,0.38,0],
    [0.84,-13,-27,4,-0.41,0.13,0.14,0.8],
    [1.75,-11,-24,2,-0.54,0.21,0.12,0.3],
    [2.51,13,-10,-2,-0.34,0.53,0.07,-0.5],
    [3.46,-4,27,-7,0.31,0.14,0.54,0.55],
    [4.35,-5,24,-6,0.46,0.17,0.81,0.4],
    [4.69,10,21,-3,0.32,0.49,0.7,-0.2],
    [5.0,-6,20,-3,0.39,0.12,0.92,0.5],
    [5.26,4,17,-2,0.33,0.35,0.81,0.1],
    [5.63,-3,16,-4,0.4,0.13,0.83,0.4],
    [6.83,2,-8,3,-0.18,0.26,0.49,0.14],
  ],
  [
    [0,-4,-14,5,-0.28,0.16,0.43,0.2],
    [0.59,-9,21,-9,0.37,0.08,0.35,1],
    [1.12,-7,19,-7,0.46,0.15,0.72,0.65],
    [1.48,6,11,-3,0.19,0.41,0.31,0.12],
    [2.13,2,0,0,-0.16,0.59,0,-0.38],
    [3.21,2,0,0,-0.17,0.58,0,-0.3],
    [3.93,22,-4,6,-0.36,0.32,0.12,0.2],
    [4.65,20,3,9,-0.44,0.36,0.43,0.28],
    [5.17,-9,-21,-9,0.31,0.08,1,0.77],
    [5.48,1,-19,-7,0.34,0.34,0.9,0.3],
    [5.75,-5,-21,-8,0.4,0.14,0.94,0.55],
    [6.66,-3,-16,-4,0.3,0.17,0.67,0.1],
  ],
  [
    [0,5,13,4,0.27,0.17,0.33,0.2],
    [0.77,-9,27,-4,0.46,0.15,0.11,0.6],
    [1.26,-4,25,-6,0.41,0.22,0.06,0.23],
    [1.98,23,7,3,-0.28,0.38,0.04,-0.45],
    [2.68,22,-8,-4,-0.39,0.36,0,-0.55],
    [3.24,19,6,-7,-0.27,0.43,0.06,0.24],
    [3.85,-11,-28,8,-0.48,0.13,0.34,0.95],
    [4.91,-9,-26,6,-0.49,0.21,0.32,0.38],
    [5.52,14,-4,1,0.12,0.34,0.14,0.05],
    [6.14,-6,19,-4,0.43,0.06,0.8,0.7],
    [6.51,6,18,-3,0.34,0.41,0.75,0.17],
    [6.95,-4,14,-4,0.37,0.11,0.65,0.45],
  ],
  [
    [0,1,15,-4,0.27,0.21,0.54,0.2],
    [0.56,-7,-23,11,-0.29,0.11,0.71,1],
    [0.89,6,-18,6,-0.08,0.72,0.35,0.16],
    [1.44,-13,-9,-11,0.51,0.03,1,0.88],
    [1.83,-4,-7,-9,0.42,0.39,0.93,0.26],
    [2.35,-9,-12,-12,0.56,0.1,1,0.55],
    [3.06,-4,-8,-6,0.31,0.25,0.86,0.37],
    [3.76,8,11,5,-0.19,0.54,0.38,0.03],
    [4.39,-9,26,13,-0.54,0.09,0.73,0.89],
    [5.38,-6,23,10,-0.46,0.19,0.61,0.26],
    [6.05,5,0,-3,0.08,0.39,0.18,-0.14],
    [6.59,-4,-7,-6,0.29,0.13,0.77,0.69],
  ],
  [
    [0,-5,-17,-4,-0.35,0.13,0.22,0.23],
    [0.38,-9,19,-2,-0.14,0.12,0.1,0.58],
    [0.98,-8,23,3,0.34,0.09,0.1,0.23],
    [1.62,14,3,-6,0.22,0.32,0.1,-0.44],
    [2.08,21,-9,-8,0.18,0.42,0.02,-0.53],
    [2.78,20,6,-4,0.23,0.4,0.02,-0.22],
    [3.28,18,5,-4,0.21,0.34,0.2,0.08],
    [3.68,-9,-23,7,-0.27,0.06,0.14,0.97],
    [4.29,-7,-27,4,-0.47,0.17,0.19,0.39],
    [5.26,-6,-25,4,-0.47,0.13,0.24,0.21],
    [5.71,1,1,-8,-0.16,0.29,0.74,0.66],
    [6.48,-4,4,-5,0.16,0.16,0.6,0.21],
  ],
  [
    [0,4,13,-4,0.19,0.34,0.43,0.2],
    [0.36,-6,-23,6,-0.29,0.12,0.66,0.87],
    [0.67,8,-15,9,-0.13,0.84,0.46,0],
    [1.08,-12,-7,-10,0.48,0.02,1,0.96],
    [1.4,1,-5,-6,0.29,0.58,0.83,0.25],
    [1.76,-7,-8,-9,0.52,0.08,1,0.64],
    [2.27,0,4,-3,0.34,0.32,0.91,0.51],
    [2.87,9,19,7,-0.18,0.68,0.67,0.09],
    [3.44,-8,27,9,-0.43,0.11,0.88,0.36],
    [4.31,-5,22,5,-0.36,0.23,0.62,0.14],
    [5.07,10,-10,-4,0.11,0.62,0.23,-0.21],
    [5.66,-10,-17,-6,0.41,0.06,0.69,0.63],
    [6.53,2,-13,-5,0.37,0.36,0.61,0.18],
    [7.15,-4,9,2,0.11,0.16,0.52,0.37],
  ],
  [
    [0,3,-11,3,-0.29,0.32,0.32,0.17],
    [1.27,12,-19,5,-0.39,0.5,0.05,-0.32],
    [2.24,-12,12,-4,0.18,0.12,0.28,0.51],
    [3.21,-9,24,-5,0.31,0.16,0.38,0.42],
    [4.17,1,19,-9,0.28,0.29,0.73,0.45],
    [4.6,-11,13,-4,0.17,0.1,1,0.88],
    [4.91,4,11,-6,0.1,0.54,0.82,0.1],
    [5.22,-7,9,-5,0.11,0.21,0.96,0.56],
    [5.58,3,8,-2,0.1,0.44,0.78,0.13],
    [6.21,-4,6,1,-0.18,0.18,0.69,0.28],
    [7.16,3,-15,4,-0.39,0.37,0.4,0.07],
  ],
]

const durations:number[] = [8.6,8.2,9,7.1,7.8,6.6,10.2]
const blinks:number[][] = [[1.92,4.68,6.49],[1.39,3.54,5.46],[1.45,3.54,6.44],
  [0.85,3.42,5.74],[1.26,3.43,5.56],[0.65,2.58,4.88,5.17],[1.61,4.9,5.56]]
const breath:number[][] = [[0,0,0,0],[1.64,-1.38,0,0.26],[3.82,0.63,0,-0.28],[5.28,-1.16,0,0.13],[7.28,0.38,0,-0.15]]
const degree = Math.PI / 180

// Solve the x-coordinate of the iOS cubic timing curve before evaluating y.
function timing(f:number):number {
  let t = f
  for (let n=0;n<4;n++) {
    const x = ((0.46*t-0.54)*t+1.08)*t
    t -= (x-f) / ((1.38*t-1.08)*t+1.08)
  }
  return ((-1.88*t+2.76)*t+0.12)*t
}

function sample(track:number[][],beat:number):number[] {
  let k = 0
  while (k+1 < track.length && track[k+1][0] <= beat) k++
  const left = track[k]
  const right = track[(k+1)%track.length]
  const ease = timing((beat-left[0])/((right[0] || 8)-left[0]))
  return left.map((value:number,i:number) => value + (right[i]-value)*ease)
}

export class Vec {
  x:number
  y:number
  z:number
  constructor(x:number=0,y:number=0,z:number=0) { this.x=x; this.y=y; this.z=z }
  plus(v:Vec):Vec { return new Vec(this.x+v.x,this.y+v.y,this.z+v.z) }
  minus(v:Vec):Vec { return new Vec(this.x-v.x,this.y-v.y,this.z-v.z) }
  length():number { return Math.sqrt(this.x*this.x+this.y*this.y+this.z*this.z) }
}

class Rotation {
  x:number
  y:number
  z:number
  w:number
  constructor(x:number=0,y:number=0,z:number=0,w:number=1) { this.x=x; this.y=y; this.z=z; this.w=w }
  static xyz(x:number,y:number,z:number):Rotation {
    const sx=Math.sin(x/2),cx=Math.cos(x/2),sy=Math.sin(y/2),cy=Math.cos(y/2),sz=Math.sin(z/2),cz=Math.cos(z/2)
    return new Rotation(sx*cy*cz-cx*sy*sz,cx*sy*cz+sx*cy*sz,cx*cy*sz-sx*sy*cz,cx*cy*cz+sx*sy*sz)
  }
  static fromTrack(p:number[]):Rotation {
    return Rotation.xyz(p[1]*degree,p[2]*degree,p[3]*degree)
  }
  static between(a:Vec,b:Vec):Rotation {
    const x=a.y*b.z-a.z*b.y,y=a.z*b.x-a.x*b.z,z=a.x*b.y-a.y*b.x
    const w=a.length()*b.length()+a.x*b.x+a.y*b.y+a.z*b.z
    const length=Math.sqrt(x*x+y*y+z*z+w*w)
    return new Rotation(x/length,y/length,z/length,w/length)
  }
  multiply(r:Rotation):Rotation {
    return new Rotation(this.w*r.x+this.x*r.w+this.y*r.z-this.z*r.y,
      this.w*r.y-this.x*r.z+this.y*r.w+this.z*r.x,
      this.w*r.z+this.x*r.y-this.y*r.x+this.z*r.w,
      this.w*r.w-this.x*r.x-this.y*r.y-this.z*r.z)
  }
  act(v:Vec):Vec {
    const tx=2*(this.y*v.z-this.z*v.y),ty=2*(this.z*v.x-this.x*v.z),tz=2*(this.x*v.y-this.y*v.x)
    return new Vec(v.x+this.w*tx+this.y*tz-this.z*ty,
      v.y+this.w*ty+this.z*tx-this.x*tz,v.z+this.w*tz+this.x*ty-this.y*tx)
  }
}

// The shared mesh uses absolute rest coordinates. Concatenate joint transforms
// before assigning geometry, so the elbow follows the shoulder and the eyes
// remain on the face while the head turns.
export class Joint {
  rotation:Rotation
  position:Vec
  constructor(position:Vec=new Vec(),rotation:Rotation=new Rotation()) {
    this.position=position
    this.rotation=rotation
  }
  restHead(hair:number):Joint {
    return this.turn(new Vec(0,1.548,0),Rotation.xyz(0,0.082,hair===2 ? 0.066 : -0.03))
  }
  portrait(side:number):Joint {
    return this.turn(new Vec(0,1.548,0), Rotation.xyz(-0.035,side*0.19,-side*0.103))
  }
  point(p:Vec):Vec { return this.position.plus(this.rotation.act(p)) }
  turn(pivot:Vec,r:Rotation):Joint {
    const combined = this.rotation.multiply(r)
    return new Joint(this.point(pivot).minus(combined.act(pivot)),combined)
  }
  shift(v:Vec):Joint { return new Joint(this.point(v),this.rotation) }
}

export class Actor {
  private style:number
  private gear:number
  private gaze:number[][]
  private lift:number[][]
  private arm:number[][] = []
  private elbow:number[][] = []
  private wrist:number[][] = []
  private shaftReach:number[][] = []
  private free:number[][] = []
  private height:number
  private rise:number
  torso:Joint = new Joint()
  head:Joint = new Joint()
  load:Joint = new Joint()
  shoulders:Joint = new Joint()
  reach:Joint = new Joint()
  forearm:Joint = new Joint()
  palm:Joint = new Joint()
  rest:Joint = new Joint()
  pole:Joint = new Joint()
  poleLength:number = 1
  brow:number = 0
  smile:number = 0
  blink:number = 1
  squint:number = 1
  closed:number = 0
  wink:number = 0
  shift:number = 0
  bend:number = 0
  glance:Vec = new Vec()
  constructor(style:number,gear:number,rise:number) {
    this.style=style
    this.gear=gear
    this.rise=rise
    this.gaze=scores[style]
    if (gear===1 || gear===3) {
      const extra:number[][] = gear===3 ? [[1.98,22,7,4],[2.64,23,-8,-4],[3.26,20,6,-6]] : [[2.05,2,0,0],[3.27,2,0,0]]
      this.gaze = this.gaze.filter((row:number[]) => row[0]<1.8 || row[0]>=3.5)
        .map((row:number[]) => row.slice(0,4)).concat(extra).sort((a:number[],b:number[]) => a[0]-b[0])
    }
    this.height = gear===3 ? 0.137 : 0.423
    const h = this.height
    this.lift = [[0,0,0],[1.16,0,0],[1.43,-0.038,0.032],[2.04,h,0.065],[2.52,h,0.065],[2.62,h-0.015,0.065],
      [2.81,h,0.065],[3.3,h,0.065],[4.03,-0.018,0.025],[4.32,0.01,0.012],[5.16,0,0]]
    if (gear===0) this.greeting()
    if (gear===2) {
      // As in TrailActing.swift, sample grip targets in actor space. Do not
      // inherit the breathing layer, which would lift the planted tip.
      this.shaftReach = scores[style].map((p:number[]) => {
        const hand = Rotation.xyz((11*p[5]-1+(style===6 ? 4 : 0))*degree,p[2]*0.49*degree,
          (-p[4]*10+p[3]*0.25)*degree).act(new Vec(-0.33,1.047-0.78,0.323))
        return [p[0],hand.x+0.126*p[4]+0.45,hand.y+0.78-0.106*p[5]+rise-0.012,hand.z-0.048*p[5]-0.405]
      })
    }
  }
  private greeting():void {
    const fast = this.style===5
    const up = fast ? 1.03 : 1.44, down = fast ? 2.22 : 3.08
    this.arm = [[0,-7,11,71],[up-0.48,-12,18,87],[up,-8,3,-9],[up+0.26,-6,2,2],[down,-7,6,-4],
      [down+0.66,-8,12,83],[down+1,-6,9,73],[5,-19,14,67],[6.45,2,6,72],[7.14,-7,11,71]]
    this.elbow = [[0,28,7,72],[up-0.4,26,7,61]]
    this.wrist = [[0,-19,26,17],[up-0.33,6,40,-14]]
    const steps = fast ? 4 : 6
    for (let i=0;i<=steps;i++) {
      const t=up+(down-up)*i/steps, strength=(i%2 ? -1 : 1)*(1-i*0.056)
      this.elbow.push([t,-4,5,-14+strength*18])
      this.wrist.push([t,-6,3,strength*21])
    }
    this.elbow.push([down+0.62,32,5,70],[down+1.1,28,7,72],[5.2,47,9,53],[6.61,28,7,72])
    this.wrist.push([down+0.72,-13,32,16],[down+1.13,-19,26,17])
    this.free = [[0,-4,0,3],[up-0.4,-21,4,4],[up,18,-5,fast ? 27 : 14],[up+0.4,9,0,8],[down,5,0,14],
      [down+0.65,-19,5,5],[4.65,6,2,9],[6,-7,0,5],[7,3,0,4]]
  }
  private phase(time:number):number {
    const period = durations[this.style]
    return ((time%period+period)%period)*8/period
  }
  step(seconds:number,nodSeconds:number):void {
    const t = this.phase(seconds)
    const p = sample(scores[this.style],t)
    const c = sample(scores[this.style],this.phase(seconds-0.095))
    const chest = Rotation.xyz((11*c[5]-1+(this.style===6 ? 4 : 0))*degree,c[2]*0.49*degree,(-c[4]*10+c[3]*0.25)*degree)
    const air = Rotation.fromTrack(sample(breath,this.phase(seconds-this.style*0.27)))
    const pivot = new Vec(0,0.78,0)
    this.torso = new Joint(new Vec(0.126*p[4],-0.106*p[5],-0.048*p[5])).turn(pivot,air)
      .shift(new Vec(0,this.rise,0)).turn(pivot,chest)
    this.head = this.torso.turn(new Vec(0,1.348,0.015),Rotation.fromTrack(sample(this.gaze,t)))
    if (nodSeconds>=0 && nodSeconds<0.46) {
      const angle = 0.095*(1-Math.cos(2*Math.PI*nodSeconds/0.46))
      this.head = this.head.turn(new Vec(0,1.548,0),Rotation.xyz(angle,0,0))
    }
    const gaze = sample(this.gaze,this.phase(seconds+0.16))
    this.glance = new Vec(gaze[2]*0.00032,-gaze[1]*0.00028,0)
    this.smile = p[6]
    this.brow = p[7]
    this.shift = p[4]
    this.bend = p[5]
    this.squint = 1-0.22*this.smile*this.smile+0.07*this.brow
    this.closed = 0
    this.wink = 0
    if (this.gear===1 && t>=2.02 && t<3.39) {
      this.wink = t<2.21 ? timing((t-2.02)/0.19) : t>3.22 ? 1-timing((t-3.22)/0.17) : 1
    } else if (this.gear!==1 && (this.style===3 || this.style===5) && t>=1.48 && t<1.98) {
      this.wink = t<1.62 ? timing((t-1.48)/0.14) : t>1.81 ? 1-timing((t-1.81)/0.17) : 1
    }
    for (const beat of blinks[this.style]) {
      if (this.gear===1 && beat>=1.84 && beat<=3.5) continue
      if (t>=beat-0.10 && t<=beat+0.16) {
        const amount = t<beat ? timing((t-beat+0.10)/0.10) : 1-timing((t-beat)/0.16)
        this.closed = amount
      }
    }
    this.blink = this.squint*(1-this.closed*0.915)
    this.load = this.torso
    if (this.gear===0) {
      this.reach = this.torso.turn(new Vec(-0.237,1.183,0),Rotation.fromTrack(sample(this.arm,t)))
      this.forearm = this.reach.turn(new Vec(-0.55,1.251,0.003),Rotation.fromTrack(sample(this.elbow,this.phase(seconds-0.095))))
      this.palm = this.forearm.turn(new Vec(-0.68,1.489,0.044),Rotation.fromTrack(sample(this.wrist,this.phase(seconds-0.16))))
      this.rest = this.torso.turn(new Vec(0.237,1.18,0),Rotation.fromTrack(sample(this.free,this.phase(seconds-0.07))))
    } else if (this.gear===2) {
      const tip = new Vec(-0.45,0.012,0.405)
      const grip = new Vec(-0.33,1.047,0.323)
      const origin = tip.minus(new Vec(0,this.rise,0))
      const shaft = grip.minus(origin)
      const reach = sample(this.shaftReach,this.phase(seconds-0.05))
      const target = new Vec(reach[1],reach[2],reach[3])
      const r = Rotation.between(shaft,target)
      this.poleLength = target.length()/shaft.length()
      this.pole = new Joint(tip.minus(r.act(new Vec(origin.x,origin.y*this.poleLength,origin.z))),r)
    } else {
      const motion = sample(this.lift,t)
      this.blink = this.squint*(1-this.closed*0.915)
    this.load = this.torso.shift(new Vec(0,motion[1],motion[2]))
      const pitch = (this.gear===3 ? -31 : -89)*degree*motion[1]/this.height
      this.shoulders = this.torso.turn(new Vec(0,1.182,0.012),Rotation.xyz(pitch,0,0))
    }
  }
}
