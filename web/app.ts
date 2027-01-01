// 猜拳画布：渲染选择出拳或对局结果两种视图，并通过 CompanionCanvas 桥提交选择。

/** 宿主窗口上注入的 CompanionCanvas 桥接口。 */
interface Window {
  onState?: (next: unknown) => void;
  CompanionCanvas: {
    send(args: Record<string, unknown>): void;
    close(): void;
    onState(fn: (next: unknown) => void): void;
  };
}

/** 猜拳画布视图：当前阶段、结果与双方出拳。 */
interface RpsView {
  view?: 'panel' | 'result';
  result?: 'win' | 'lose' | 'draw';
  ai?: string;
  user?: string;
  choices?: string[];
  names?: Record<string, string>;
}

/** 面板文案。 */
interface Panel {
  text?: string;
}

/** 宿主推送给画布的完整插件状态。 */
interface RpsState {
  canvas?: RpsView;
  panel?: Panel;
}

const EMOJI: Record<string, string> = { rock: '✊', scissors: '✌', paper: '✋' };
let state: RpsState | null = null;

/** 按 id 取页面节点，节点不存在时直接抛错。 */
function el<T extends HTMLElement>(id: string): T {
  const node = document.getElementById(id);
  if (!node) throw new Error('missing element: ' + id);
  return node as T;
}

const body = el<HTMLDivElement>('body');
const actions = el<HTMLDivElement>('actions');
const title = el<HTMLDivElement>('title');

/** 动作经构建期内联的 CompanionCanvas 串行回传，避免连续伪导航被 WebView 丢掉。 */
function send(args: Record<string, unknown>): void {
  window.CompanionCanvas.send(args);
}

/** 请求宿主关闭当前画布。 */
function closeCanvas(): void {
  window.CompanionCanvas.close();
}

/** 在操作区追加一个按钮并绑定点击回调。 */
function button(label: string, fn: () => void, danger?: boolean): void {
  const b = document.createElement('button');
  b.type = 'button'; b.textContent = label;
  if (danger) b.className = 'danger';
  b.addEventListener('click', fn);
  actions.appendChild(b);
}

/** 取手势的显示名称，缺失时回退为原始值。 */
function nameOf(c: RpsView, move?: string): string {
  return (c.names && move && c.names[move]) || move || '?';
}

/** 按当前状态渲染结果视图或开局选择视图。 */
function render(): void {
  if (!state) return;
  body.innerHTML = ''; actions.innerHTML = '';
  const c: RpsView = state.canvas || {};
  const panel: Panel = state.panel || {};
  if (c.view === 'result') {
    title.textContent = c.result === 'win' ? '这局我赢了' : (c.result === 'lose' ? '这局你赢了' : '平局');
    const row = document.createElement('div'); row.className = 'versus';
    row.innerHTML = '<div class="side"><small>我</small><strong>' + (EMOJI[c.ai || ''] || '?') + '</strong>'
      + nameOf(c, c.ai) + '</div><div class="vs">VS</div>'
      + '<div class="side"><small>你</small><strong>' + (EMOJI[c.user || ''] || '?') + '</strong>'
      + nameOf(c, c.user) + '</div>';
    body.appendChild(row);
    const hint = document.createElement('div'); hint.className = 'hint'; hint.textContent = panel.text || '';
    body.appendChild(hint);
    button('再来一局', () => send({ mode: 'canvas' }));
    button('退出', closeCanvas, true);
    return;
  }
  title.textContent = '猜拳开局 · 你出什么？';
  const h = document.createElement('div'); h.className = 'hint';
  h.textContent = panel.text || '选一个出拳';
  body.appendChild(h);
  const row2 = document.createElement('div'); row2.className = 'actions';
  (c.choices || ['rock', 'scissors', 'paper']).forEach((move) => {
    const b = document.createElement('button'); b.type = 'button';
    b.textContent = (EMOJI[move] || '') + ' ' + nameOf(c, move);
    b.addEventListener('click', () => send({ mode: 'canvas', choice: move }));
    row2.appendChild(b);
  });
  body.appendChild(row2);
  button('退出', closeCanvas, true);
}

window.CompanionCanvas.onState((next: unknown): void => {
  try {
    state = JSON.parse(typeof next === 'string' ? next : JSON.stringify(next)) as RpsState;
  } catch (_) {
    return;
  }
  render();
});
