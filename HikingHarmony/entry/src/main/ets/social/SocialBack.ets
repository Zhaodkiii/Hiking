// Only the currently mounted social page owns the system back gesture.
// A late aboutToDisappear from the previous route must not clear its successor.
type BackHandler = () => boolean
let current: BackHandler | undefined = undefined

export function mountSocialBack(handler: BackHandler): void {
  current = handler
}

export function unmountSocialBack(handler: BackHandler): void {
  if (current === handler) current = undefined
}

export function socialBack(): boolean {
  return current ? current() : false
}
