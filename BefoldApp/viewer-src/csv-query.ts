// CSV/TSV の見出しから行う並べ替えと絞り込み。
//
// 並べ替えは Swift がファイル全体に対して行い、先頭から描き直す(読み込み済みの行だけを
// 並べると、続きを読み込んだときに順序が崩れる)。ここは操作を Swift へ送り、届いた状態を
// 見出しと件数へ映すだけを受け持つ。

import { _MSG_CSV_QUERY_CHANGED, _mmdCanPostMessage, _mmdPostMessage } from './bridge.js';
import type { CsvColumnFormat } from './csv-columns.js';
import { closeCsvFilter, csvFilterColumn, openCsvFilter } from './csv-filter-popover.js';
import { _mmdDocID } from './doc-id.js';

var EMPTY: ViewerCsvQuery = { sort: null, filters: [] };

// 送ったクエリ。続けて操作したときに、描き直しを待たずに次の操作を重ねるために持つ。
// 描画のたびに Swift の状態で上書きする。
var query: ViewerCsvQuery = EMPTY;
var status: ViewerCsvStatus | null = null;
var ownerDocID: number | null = null;
var baseFormats: CsvColumnFormat[] | null = null;
// 描き直しで消える見出しのボタンへ、フォーカスを戻すための位置。
var focusIndex: number | null = null;

// 描画の前に、Swift が当てたクエリを受け取る。
function adoptCsvStatus(newStatus: ViewerCsvStatus | null, docID: number | null): void {
  if (docID === null || docID !== ownerDocID) {
    closeCsvFilter();
    baseFormats = null;
  }
  ownerDocID = docID;
  status = newStatus;
  query = newStatus?.query ?? EMPTY;
  var active = document.activeElement;
  focusIndex =
    active instanceof HTMLElement && active.matches('.csv-query-button')
      ? queryButtons().indexOf(active)
      : null;
}

// 並べ替え・絞り込みの前に判定した列の書式。元の順の表を描くときは null。
function csvBaseFormats(): CsvColumnFormat[] | null {
  return status ? baseFormats : null;
}

function recordCsvBaseFormats(formats: CsvColumnFormat[]): void {
  if (!status) baseFormats = formats;
}

// 絞り込み中に出す件数。絞り込んでいなければ空。
function csvFilterStatusText(): string {
  if (!status || status.query.filters.length === 0) return '';
  return (window._mmdUIStrings?.csvMatched || '{matched} of {total} rows')
    .replace('{matched}', status.matched.toLocaleString())
    .replace('{total}', status.total.toLocaleString());
}

function send(next: ViewerCsvQuery): void {
  query = next;
  _mmdPostMessage(_MSG_CSV_QUERY_CHANGED, { query: next, document: _mmdDocID.current() });
}

// 昇順 → 降順 → 元の順。
function toggleSort(column: number): void {
  var current = query.sort?.column === column ? query.sort : null;
  var sort = current?.descending ? null : { column: column, descending: current !== null };
  send({ sort: sort, filters: query.filters });
}

function setFilter(column: number, condition: string, value: string, isActive: boolean): void {
  var filters = query.filters.filter((filter) => filter.column !== column);
  if (isActive) filters.push({ column: column, condition: condition, value: value });
  if (JSON.stringify(filters) !== JSON.stringify(query.filters)) {
    send({ sort: query.sort, filters: filters });
  }
}

function clearCsvFilters(): void {
  closeCsvFilter();
  send({ sort: query.sort, filters: [] });
}

function showFilter(column: number, name: string, anchor: HTMLElement): void {
  if (csvFilterColumn() === column) {
    closeCsvFilter();
    return;
  }
  openCsvFilter({
    column: column,
    name: name,
    anchor: anchor,
    current: query.filters.find((filter) => filter.column === column),
    onChange: (condition, value, isActive) => {
      setFilter(column, condition, value, isActive);
    },
    onClose: () => {
      queryButtons()[column * 2 + 1]?.focus({ preventScroll: true });
    },
  });
}

function queryButtons(): HTMLElement[] {
  return Array.from(document.querySelectorAll<HTMLElement>('.csv-query-button'));
}

function makeButton(kind: 'sort' | 'filter', name: string): HTMLButtonElement {
  var strings = window._mmdUIStrings;
  var button = document.createElement('button');
  button.type = 'button';
  button.className = 'csv-query-button csv-' + kind + '-button';
  button.tabIndex = -1;
  var label =
    kind === 'sort'
      ? strings?.csvSort || 'Sort by {column}'
      : strings?.csvFilter || 'Filter {column}';
  // 見出しに $& などがあっても置換の指定として読ませない。
  button.title = label.replace('{column}', () => name);
  button.setAttribute('aria-label', button.title);
  return button;
}

// 見出しへボタンを付け、いまの状態を映す。続きの読み込みで増えた列にも呼ぶ。
function installCsvQuery(table: HTMLTableElement): void {
  if (!_mmdCanPostMessage(_MSG_CSV_QUERY_CHANGED)) return;
  var headers = table.tHead?.rows[0]?.cells;
  if (!headers) return;
  Array.from(headers).forEach((header, column) => {
    if (header.querySelector('.csv-query-controls')) return;
    var name = header.textContent?.trim() || String(column + 1);
    var controls = document.createElement('span');
    controls.className = 'csv-query-controls';
    var sortButton = makeButton('sort', name);
    var filterButton = makeButton('filter', name);
    filterButton.setAttribute('aria-haspopup', 'dialog');
    filterButton.addEventListener('click', () => {
      showFilter(column, name, filterButton);
    });
    controls.append(sortButton, filterButton);
    header.append(controls);
    header.classList.add('csv-sortable');
    header.addEventListener('click', (event) => {
      if (isSortClick(event, sortButton)) toggleSort(column);
    });
    var sorted = query.sort?.column === column ? query.sort : null;
    if (sorted) {
      header.setAttribute('aria-sort', sorted.descending ? 'descending' : 'ascending');
    }
    var isFiltered = query.filters.some((filter) => filter.column === column);
    filterButton.setAttribute('aria-pressed', String(isFiltered));
  });
  installRovingFocus(table);
}

// 見出しの文字・余白・並べ替えボタンのクリックか。列幅のつまみやリンク、文字を選ぶドラッグは除く。
function isSortClick(event: MouseEvent, sortButton: HTMLElement): boolean {
  if (!(event.target instanceof Element)) return false;
  if (sortButton.contains(event.target)) return true;
  if (event.target.closest('a, button, .csv-resize-handle, .path-ref')) return false;
  // 続けて押すと見出しの語が選ばれる。描き直しの遅い大きな表でも、2 回目を捨てない。
  return event.detail > 1 || (window.getSelection()?.toString() ?? '') === '';
}

// Tab で止まるのは表全体で 1 つにし、左右の矢印で移る(列幅のつまみと同じ)。
function installRovingFocus(table: HTMLTableElement): void {
  var row = table.tHead!.rows[0]!;
  var buttons = queryButtons();
  if (buttons[0] && !buttons.some((button) => button.tabIndex === 0)) buttons[0].tabIndex = 0;
  if (row.dataset['csvQuery']) return;
  row.dataset['csvQuery'] = 'true';
  row.addEventListener('focusin', (event) => {
    if (!(event.target instanceof HTMLElement) || !event.target.matches('.csv-query-button'))
      return;
    for (var button of queryButtons()) button.tabIndex = button === event.target ? 0 : -1;
  });
  row.addEventListener('keydown', (event) => {
    if (event.key !== 'ArrowLeft' && event.key !== 'ArrowRight') return;
    if (!(event.target instanceof HTMLElement)) return;
    var all = queryButtons();
    var index = all.indexOf(event.target);
    if (index === -1) return;
    event.preventDefault();
    event.stopPropagation();
    all[index + (event.key === 'ArrowRight' ? 1 : -1)]?.focus();
  });
}

// 描画の終わりに呼ぶ。表でなくなったら絞り込みの窓を閉じ、表ならフォーカスを戻す。
function finishCsvQuery(isTable: boolean): void {
  if (!isTable) closeCsvFilter();
  else if (focusIndex !== null) queryButtons()[focusIndex]?.focus({ preventScroll: true });
  focusIndex = null;
}

function _mmdInitCsvQuery(): void {
  var clear = document.getElementById('mmd-csv-clear-btn')!;
  clear.textContent = window._mmdUIStrings?.csvClearFilters || 'Clear Filters';
  clear.addEventListener('click', clearCsvFilters);
}

export {
  _mmdInitCsvQuery,
  adoptCsvStatus,
  csvBaseFormats,
  csvFilterStatusText,
  finishCsvQuery,
  installCsvQuery,
  recordCsvBaseFormats,
};
