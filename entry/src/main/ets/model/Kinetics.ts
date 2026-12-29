// Exact solution of a damped oscillator with a first-order drive. The extra pole
// retains acceleration as well as velocity when the target or stiffness changes.
export class Spring {
  speed: number = 0;
  acceleration: number = 0;

  private drive: number = 0;

  constructor(public value: number = 0) {}

  // A fling carries finite momentum into the oscillator. Spread it over two
  // short exponential decays instead of changing the camera speed at touch-up.
  // The impulse integral is deltaV and its initial acceleration is zero.
  carry(deltaV: number): void {
    if (Number.isFinite(deltaV)) this.drive += deltaV;
  }

  moving(goal: number): boolean {
    return Math.abs(goal - this.value) > 0.0004 || Math.abs(this.speed) > 0.006 ||
      Math.abs(this.acceleration) > 0.24 || Math.abs(this.drive) > 0.001;
  }

  snap(to: number): void {
    this.value = to;
    this.speed = 0;
    this.acceleration = 0;
    this.drive = 0;
  }

  step(goal: number, seconds: number, response: number, damping: number): void {
    if (!Number.isFinite(seconds) || seconds <= 0) return;
    const omega = 2 * Math.PI / response;
    const decay = omega * damping;
    const freq = omega * Math.sqrt(1 - damping * damping);
    const angle = freq * seconds;
    const c = Math.cos(angle);
    const s = Math.sin(angle) / freq;
    const e = Math.exp(-decay * seconds);
    const pole = 6 * omega;
    const w2 = omega * omega;
    const rate = 2.5 * omega;
    const push = this.drive * (rate * pole / (pole - rate));
    const tail = push / (rate * rate - 2 * decay * rate + w2);
    const impulse = (this.acceleration + 2 * decay * this.speed + w2 * (this.value - goal) - push) /
      (pole * pole - 2 * decay * pole + w2);
    const delta = this.value - goal - impulse - tail;
    const velocity = this.speed + pole * impulse + rate * tail;
    const fade = this.drive === 0 ? 0 : Math.exp(-rate * seconds);
    this.drive *= fade;
    const inertia = tail * fade;
    const force = impulse * Math.exp(-pole * seconds);
    const pos = e * (delta * c + (velocity + decay * delta) * s);
    const vel = e * (velocity * c - (decay * velocity + w2 * delta) * s);
    this.value = goal + pos + force + inertia;
    this.speed = vel - pole * force - rate * inertia;
    this.acceleration = pole * pole * force + rate * rate * inertia - 2 * decay * vel - w2 * pos;
  }
}
