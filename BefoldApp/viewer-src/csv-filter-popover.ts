// 1 列の絞り込み条件を入れる小さな窓。入力のたびに表が描き直されるので、表の外に置いて
// フォーカスと入力中の文字を保つ。位置も開いたときのまま動かさない。

var CSV_CONDITIONS: [string, string][] = [
  ['contains', 'contains'],
  ['notContains', 'does not contain'],
  ['equals', 'equals'],
  ['notEquals', 'does not equal'],
  ['greater', 'greater than'],
  ['greaterOrEqual', 'at least'],
  ['less', 'less than'],
  ['lessOrEqual', 'at most'],
  ['blank', 'is empty'],
  ['notBlank', 'is not empty'],
];
var WITHOUT_VALUE = new Set(['blank', 'notBlank']);
// 打ち終わりを待つ時間。大きな表で 1 文字ごとに全行を調べ直さない。
var TYPING_DELAY_MS = 200;
var EDGE_MARGIN = 8;

interface CsvFilterRequest {
  column: number;
  name: string;
  anchor: HTMLElement;
  current: { condition: string; value: string } | undefined;
  onChange: (condition: string, value: string, isActive: boolean) => void;
  // キー操作で閉じたとき。開いたボタンへフォーカスを戻すために使う。
  onClose: () => void;
}

var openColumn: number | null = null;
var dismiss: (() => void) | undefined;

function csvFilterColumn(): number | null {
  return openColumn;
}

function closeCsvFilter(): void {
  dismiss?.();
}

function makeConditionMenu(selected: string): HTMLSelectElement {
  var strings = window._mmdUIStrings;
  var menu = document.createElement('select');
  menu.setAttribute('aria-label', strings?.csvFilterCondition || 'Condition');
  for (var [value, fallback] of CSV_CONDITIONS) {
    menu.add(new Option(strings?.csvConditions?.[value] || fallback, value));
  }
  menu.value = selected;
  return menu;
}

function makeValueInput(value: string): HTMLInputElement {
  var input = document.createElement('input');
  input.type = 'text';
  input.value = value;
  input.placeholder = window._mmdUIStrings?.csvFilterValue || 'Value';
  input.setAttribute('aria-label', input.placeholder);
  input.spellcheck = false;
  input.autocomplete = 'off';
  return input;
}

function place(panel: HTMLElement, anchor: HTMLElement): void {
  var rect = anchor.getBoundingClientRect();
  var maxLeft = window.innerWidth - panel.offsetWidth - EDGE_MARGIN;
  var maxTop = window.innerHeight - panel.offsetHeight - EDGE_MARGIN;
  panel.style.left = Math.max(EDGE_MARGIN, Math.min(rect.left, maxLeft)) + 'px';
  panel.style.top = Math.max(EDGE_MARGIN, Math.min(rect.bottom + 4, maxTop)) + 'px';
}

function openCsvFilter(request: CsvFilterRequest): void {
  closeCsvFilter();
  var strings = window._mmdUIStrings;
  var panel = document.createElement('div');
  panel.className = 'csv-filter-popover';
  panel.setAttribute('role', 'dialog');
  panel.setAttribute(
    'aria-label',
    (strings?.csvFilter || 'Filter {column}').replace('{column}', () => request.name),
  );
  var menu = makeConditionMenu(request.current?.condition ?? 'contains');
  var input = makeValueInput(request.current?.value ?? '');
  var clear = document.createElement('button');
  clear.type = 'button';
  clear.textContent = strings?.csvClearFilter || 'Clear';
  panel.append(menu, input, clear);
  document.body.append(panel);

  var timer: ReturnType<typeof setTimeout> | undefined;
  function apply(): void {
    clearTimeout(timer);
    var ignoresValue = WITHOUT_VALUE.has(menu.value);
    input.hidden = ignoresValue;
    var value = ignoresValue ? '' : input.value;
    request.onChange(menu.value, value, ignoresValue || value.trim() !== '');
  }
  function applySoon(): void {
    clearTimeout(timer);
    timer = setTimeout(apply, TYPING_DELAY_MS);
  }
  function onPointerDown(event: Event): void {
    var target = event.target;
    // 開いたボタンのクリックは、ボタン側が閉じる。
    if (target instanceof Element && target.closest('.csv-filter-button')) return;
    if (!(target instanceof Node) || !panel.contains(target)) close();
  }
  // 待っている入力は、閉じる前に反映する。
  function close(): void {
    apply();
    dismiss?.();
  }
  dismiss = () => {
    clearTimeout(timer);
    document.removeEventListener('pointerdown', onPointerDown, true);
    panel.remove();
    openColumn = null;
    dismiss = undefined;
  };

  menu.addEventListener('change', () => {
    apply();
    if (!input.hidden) input.focus();
  });
  input.addEventListener('input', (event) => {
    // 変換中の読みで絞り込まない。
    if (!(event instanceof InputEvent && event.isComposing)) applySoon();
  });
  input.addEventListener('compositionend', applySoon);
  clear.addEventListener('click', () => {
    input.value = '';
    menu.value = 'contains';
    close();
    request.onClose();
  });
  panel.addEventListener('keydown', (event) => {
    // 文書のスクロールや検索のキー操作へ渡さない。
    if (!event.metaKey) event.stopPropagation();
    var confirms = event.key === 'Enter' && event.target === input;
    if (event.isComposing || event.keyCode === 229 || !(confirms || event.key === 'Escape')) return;
    event.preventDefault();
    close();
    request.onClose();
  });
  document.addEventListener('pointerdown', onPointerDown, true);

  openColumn = request.column;
  input.hidden = WITHOUT_VALUE.has(menu.value);
  place(panel, request.anchor);
  (input.hidden ? menu : input).focus();
  input.select();
}

export { closeCsvFilter, csvFilterColumn, openCsvFilter };
