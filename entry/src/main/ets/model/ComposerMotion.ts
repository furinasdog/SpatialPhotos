// Positions are in vp, timestamps in seconds. The state machine is independent
// of ArkUI so that a gesture can be replayed at any display refresh rate.
export enum Quality { Fast = -1, None = 0, High = 1 }
export enum Interaction { Entering, Hover, Held, Settling, Sending, Working, Complete }

function limit(value: number, low: number, high: number): number {
  return Math.min(high, Math.max(low, value));
}

function dir(x: number): Quality {
  return x < 0 ? Quality.Fast : (x > 0 ? Quality.High : Quality.None);
}

function mix(t: number): number {
  const p = limit(t, 0, 1);
  return p * p * p * (10 + p * (6 * p - 15));
}

// Exact solution of a damped oscillator with a first-order drive. The extra pole
// retains acceleration as well as velocity when the target or stiffness changes.
export class Spring {
  speed: number = 0;
  acceleration: number = 0;

  constructor(public value: number = 0) {}

  snap(to: number): void {
    this.value = to;
    this.speed = 0;
    this.acceleration = 0;
  }

  step(goal: number, seconds: number, response: number, damping: number): void {
    const omega = 2 * Math.PI / response;
    const decay = omega * damping;
    const freq = omega * Math.sqrt(1 - damping * damping);
    const angle = freq * seconds;
    const c = Math.cos(angle);
    const s = Math.sin(angle) / freq;
    const e = Math.exp(-decay * seconds);
    const pole = 6 * omega;
    const w2 = omega * omega;
    const impulse = (this.acceleration + 2 * decay * this.speed + w2 * (this.value - goal)) /
      (pole * pole - 2 * decay * pole + w2);
    const delta = this.value - goal - impulse;
    const velocity = this.speed + pole * impulse;
    const force = impulse * Math.exp(-pole * seconds);
    const pos = e * (delta * c + (velocity + decay * delta) * s);
    const vel = e * (velocity * c - (decay * velocity + w2 * delta) * s);
    this.value = goal + pos + force;
    this.speed = vel - pole * force;
    this.acceleration = pole * pole * force - 2 * decay * vel - w2 * pos;
  }
}

export class CardPose {
  x: number = 0;
  y: number = 0;
  scale: number = 1;
  pitch: number = 0;
  yaw: number = 0;
  roll: number = 0;
  lift: number = 0;
  emphasis: number = 0;
  light: number = 0;
  direction: number = 0;
  ready: Quality = Quality.None;
  chosen: Quality = Quality.None;
  progress: number = 0;
  end: number = 0;
  opacity: number = 0;
}

export class ComposerMotion {
  state: Interaction = Interaction.Entering;
  reduced: boolean = false;
  armed: Quality = Quality.None;
  chosen: Quality = Quality.None;
  private threshold: number = 84;
  private elapsed: number = 0;
  private idle: number = 0;
  private age: number = 0;
  private startX: number = 0;
  private startY: number = 0;
  private fingerX: number = 0;
  private fingerY: number = 0;
  private prevX: number = 0;
  private prevY: number = 0;
  private last: number = 0;
  private vx: number = 0;
  private vy: number = 0;
  private grip: number = 0;
  private grabX: number = 0;
  private grabY: number = 0;
  private horizontal: Spring = new Spring();
  private vertical: Spring = new Spring(68);
  private zoom: Spring = new Spring(0.74);
  private pitch: Spring = new Spring(11);
  private yaw: Spring = new Spring(-7);
  private roll: Spring = new Spring(-4.6);
  private lift: Spring = new Spring(-0.3);
  private focus: Spring = new Spring();
  private emphasis: Spring = new Spring();
  private working: Spring = new Spring();
  private ending: Spring = new Spring();

  configure(width: number, reduced: boolean): void {
    this.threshold = limit(width * 0.234, 64, 114);
    this.reduced = reduced;
    if (reduced) {
      if (this.state === Interaction.Entering || this.state === Interaction.Settling) this.set(Interaction.Hover);
      this.visuals(0);
    }
  }

  private set(next: Interaction): void {
    this.state = next;
    this.elapsed = 0;
  }

  private get locked(): boolean {
    return this.state === Interaction.Working || this.state === Interaction.Complete;
  }

  // Displacement remains 1:1 through the release threshold, then compresses
  // asymptotically. The inverse lets a second grab start at the exact drawn pose.
  private stretch(x: number): number {
    const extra = Math.abs(x) / this.threshold - 1;
    if (extra <= 0) return x;
    return Math.sign(x) * this.threshold * (1 + 0.82 * extra / (0.82 + extra));
  }

  private unstretch(x: number): number {
    const extra = Math.abs(x) / this.threshold - 1;
    if (extra <= 0) return x;
    return Math.sign(x) * this.threshold * (1 + 0.82 * extra / Math.max(0.1, 0.82 - extra));
  }

  begin(x: number, y: number, time: number, grip: number): boolean {
    if (this.locked || this.state === Interaction.Held) return false;
    this.chosen = Quality.None;
    this.armed = Quality.None;
    this.set(Interaction.Held);
    this.startX = this.unstretch(this.horizontal.value);
    this.startY = this.vertical.value;
    this.grabX = this.horizontal.value;
    this.grabY = this.vertical.value;
    this.prevX = this.fingerX = x;
    this.prevY = this.fingerY = y;
    this.last = time;
    this.grip = limit(grip, -1, 1);
    // Only the two axes directly constrained by the finger stop on contact.
    // Lift, rotation, highlights and both direction indicators retain velocity.
    this.horizontal.snap(this.grabX);
    this.vertical.snap(this.grabY);
    this.vx = this.vy = 0;
    return true;
  }

  move(x: number, y: number, time: number): boolean {
    if (this.state !== Interaction.Held) return false;
    const dt = time - this.last;
    if (dt > 0.0005) {
      const k = 1 - Math.exp(-dt * 38);
      this.vx += k * (limit((x - this.prevX) / dt, -2300, 2300) - this.vx);
      this.vy += k * (limit((y - this.prevY) / dt, -1600, 1600) - this.vy);
      this.last = time;
      this.prevX = x;
      this.prevY = y;
    }
    const dx = x - this.fingerX;
    const dy = y - this.fingerY;
    const target = this.stretch(this.startX + dx);
    this.horizontal.value = target;
    this.vertical.value = this.startY + 40 * Math.tanh(dy / 98);
    const hand = dir(target);
    const was = this.armed;
    const sideways = Math.abs(dx) >= Math.max(9, Math.abs(dy) * 1.13);
    const threshold = was === hand ? 0.79 : 1;
    this.armed = sideways && Math.abs(target) >= this.threshold * threshold ? hand : Quality.None;
    return this.armed !== Quality.None && was !== this.armed;
  }

  release(time: number): void {
    if (this.state !== Interaction.Held) return;
    const dx = this.prevX - this.fingerX;
    const dy = this.prevY - this.fingerY;
    const hand = dir(this.horizontal.value);
    const decay = Math.exp(-Math.max(0, time - this.last - 0.025) * 32);
    const vx = this.vx * decay;
    const vy = this.vy * decay;
    const projected = hand * (this.horizontal.value + vx * 0.095);
    const quick = hand * vx > 390 && Math.abs(vx) > Math.abs(vy) * 1.1 &&
      hand * dx > 24 && projected >= this.threshold;
    const retracting = hand * vx < -270 || (hand * dx < -6 && Math.abs(this.horizontal.value) < Math.abs(this.grabX));
    if (hand !== Quality.None && !retracting && Math.abs(dx) > Math.abs(dy) * 1.1 &&
      (this.armed === hand || quick)) {
      this.send(hand, vx, vy);
    } else {
      this.returnHome(vx, vy);
    }
  }

  private returnHome(vx: number, vy: number): void {
    this.armed = Quality.None;
    this.chosen = Quality.None;
    this.horizontal.speed = limit(vx * 0.42, -420, 420);
    this.vertical.speed = limit(vy * 0.32, -240, 240);
    this.set(Interaction.Settling);
    if (this.reduced) this.visuals(0);
  }

  cancel(): void {
    if (this.state === Interaction.Held || this.state === Interaction.Sending) this.returnHome(0, 0);
  }

  tap(choice: Quality): void {
    if (!this.locked && this.state !== Interaction.Held && choice !== Quality.None) {
      this.send(choice, 0, 0);
    }
  }

  private send(choice: Quality, vx: number, vy: number): void {
    this.set(Interaction.Sending);
    this.chosen = choice;
    this.armed = choice;
    this.horizontal.speed = limit(this.horizontal.speed + vx * 0.5, -670, 670);
    this.vertical.speed = limit(this.vertical.speed + vy * 0.32, -260, 260);
  }

  resumeWork(choice: Quality): void {
    if (this.locked) return;
    this.set(Interaction.Working);
    this.armed = Quality.None;
    this.chosen = choice;
    if (this.reduced) this.visuals(0);
  }

  reoffer(): void {
    if (this.state !== Interaction.Working) return;
    this.chosen = Quality.None;
    this.armed = Quality.None;
    this.set(Interaction.Settling);
    if (this.reduced) this.visuals(0);
  }

  finish(): void {
    if (this.state === Interaction.Working) this.set(Interaction.Complete);
  }

  private drive(axis: Spring, goal: number, seconds: number, period: number, damping: number): void {
    if (this.reduced) axis.snap(goal);
    else axis.step(goal, seconds, period, damping);
  }

  private visuals(dt: number): void {
    const held = this.state === Interaction.Held;
    const sending = this.state === Interaction.Sending;
    const completed = this.state === Interaction.Complete;
    const processing = this.locked;
    const hovering = this.state === Interaction.Hover || this.state === Interaction.Entering || processing;
    if (hovering) this.idle += dt;
    const angle = this.idle * 1.65;
    const wave = this.reduced || !hovering ? 0 : Math.sin(angle);
    if (!held) {
      const x = sending && !this.reduced ? this.chosen * this.threshold * 1.30 : 0;
      const y = sending && !this.reduced ? -15 : (completed && !this.reduced ? -22 : -4.6 * wave);
      this.drive(this.horizontal, x, dt, sending ? 0.245 : 0.446, sending ? 0.83 : 0.62);
      this.drive(this.vertical, y, dt, sending ? 0.32 : 0.56, sending ? 0.78 : 0.67);
    }
    const lateral = limit(this.horizontal.value / this.threshold, -1.38, 1.38);
    const dragY = (this.vertical.value - this.grabY) / 40;
    const speed = held ? limit(this.vx / 1400, -1, 1) : 0;
    const focus = sending || processing ? this.chosen : (held ? limit(lateral, -1, 1) : 0);
    const locked = this.armed !== Quality.None && (held || sending);
    const roll = (held ? 5.4 - 4.1 * this.grip : 5.4) * lateral + 0.7 * wave;
    const yaw = -9.2 * lateral - 3.4 * speed + (hovering ? 1.9 * Math.cos(angle * 0.83) : 0);
    const pitch = held ? 5.1 * dragY - 3.3 * this.grip : 1.4 * wave;
    this.drive(this.yaw, this.reduced ? 0 : yaw, dt, 0.31, 0.64);
    this.drive(this.pitch, this.reduced ? 0 : pitch, dt, 0.34, 0.61);
    this.drive(this.roll, this.reduced ? 0 : roll, dt, 0.27, 0.66);
    this.drive(this.lift, held || sending ? 1 : (processing ? 0.25 : 0.38 + 0.14 * wave), dt, 0.35, 0.66);
    const scale = completed ? 0.84 : (processing ? 0.91 : (sending ? 0.945 : (held ? 1.044 : 1)));
    this.drive(this.zoom, this.reduced ? 1 : scale, dt, held ? 0.26 : 0.50, 0.61);
    this.drive(this.focus, focus, dt, 0.215, 0.77);
    this.drive(this.emphasis, locked ? 1 : 0, dt, 0.31, 0.57);
    this.drive(this.working, processing ? 1 : 0, dt, 0.35, 0.79);
    this.drive(this.ending, completed ? 1 : 0, dt, 0.41, 0.74);
  }

  // The sole commit edge is Sending -> Working. No timer callback can outlive
  // a cancelled gesture or race a re-grab during the short throw.
  advance(seconds: number): Quality {
    const dt = Number.isFinite(seconds) ? limit(seconds, 0, 1 / 18) : 0;
    this.elapsed += dt;
    this.age += dt;
    let decision = Quality.None;
    if (this.state === Interaction.Entering && this.elapsed >= 0.76 ||
      this.state === Interaction.Settling && this.elapsed >= 0.58) {
      this.set(Interaction.Hover);
    } else if (this.state === Interaction.Sending && (this.reduced || this.elapsed >= 0.15)) {
      decision = this.chosen;
      this.armed = Quality.None;
      this.set(Interaction.Working);
    }
    this.visuals(dt);
    if (this.state === Interaction.Held) this.vx *= Math.exp(-dt * 1.8);
    return decision;
  }

  pose(): CardPose {
    const p = new CardPose();
    p.x = this.horizontal.value;
    p.y = this.vertical.value;
    p.scale = this.zoom.value;
    p.yaw = this.yaw.value;
    p.roll = this.roll.value;
    p.pitch = this.pitch.value;
    p.lift = limit(this.lift.value, 0, 1.1);
    p.direction = limit(this.focus.value, -1, 1);
    p.emphasis = limit(this.emphasis.value, 0, 1.12);
    p.ready = this.armed;
    p.chosen = this.chosen;
    p.opacity = this.reduced ? 1 : mix(this.age / 0.18);
    p.light = limit(p.yaw / 14 + p.pitch / 40, -1, 1);
    p.progress = limit(this.working.value, 0, 1);
    p.end = limit(this.ending.value, 0, 1);
    return p;
  }
}
