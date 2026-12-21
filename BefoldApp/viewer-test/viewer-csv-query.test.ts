// CSV/TSV の見出しから行う並べ替え・絞り込みのテスト。並べ替えそのものは Swift が行うので、
// ここでは「何を送るか」と「届いた状態をどう映すか」を確かめる。
import { afterEach, describe, expect, jest, test } from '@jest/globals';

import { loadViewerMain } from './support/viewerMainHarness.js';

const CSV = 'Name,Qty\nb,2\na,1\n';

function setup() {
  const viewer = loadViewerMain();
  const sent: { query: ViewerCsvQuery; document: number | null }[] = [];
  viewer.window.webkit = {
    messageHandlers: {
      csvQueryChanged: {
        postMessage: (payload) => {
          sent.push(payload as (typeof sent)[number]);
        },
      },
    },
  };
  async function draw(
    query: ViewerCsvQuery | null,
    { csv = CSV, matched = 2, docID = 1, mode = 'rendered' as 'rendered' | 'source' } = {},
  ) {
    await viewer.main.render(csv, 'csv', ',', {
      mode,
      lineNumbers: false,
      diffLayout: 'inline',
      truncation: { isTruncated: false, lineCount: 0, failed: false },
      docID,
      csv: query ? { query, matched, total: 1234 } : null,
    });
  }
  const header = (column: number) => viewer.document.querySelectorAll('th')[column]!;
  const filterButton = (column: number) =>
    header(column).querySelector<HTMLElement>('.csv-filter-button')!;
  const popover = () => viewer.document.querySelector('.csv-filter-popover');
  return { ...viewer, sent, draw, header, filterButton, popover };
}

type Viewer = ReturnType<typeof setup>;

function typeValue(viewer: Viewer, value: string, isComposing = false): HTMLInputElement {
  const input = viewer.popover()!.querySelector('input')!;
  input.value = value;
  input.dispatchEvent(new viewer.window.InputEvent('input', { bubbles: true, isComposing }));
  return input;
}

afterEach(() => {
  jest.useRealTimers();
});

describe('並べ替え', () => {
  test('見出しを押すたびに昇順・降順・元の順へ進む', async () => {
    const viewer = setup();
    await viewer.draw(null);
    viewer.header(1).click();
    expect(viewer.sent).toEqual([
      { query: { sort: { column: 1, descending: false }, filters: [] }, document: 1 },
    ]);
    await viewer.draw(viewer.sent[0]!.query);
    expect(viewer.header(1).getAttribute('aria-sort')).toBe('ascending');
    expect(viewer.header(0).hasAttribute('aria-sort')).toBe(false);

    viewer.header(1).click();
    await viewer.draw(viewer.sent[1]!.query);
    expect(viewer.header(1).getAttribute('aria-sort')).toBe('descending');

    viewer.header(1).click();
    expect(viewer.sent[2]!.query.sort).toBeNull();
  });

  test('続けて押したときに見出しの語が選ばれても、2 回目を捨てない', async () => {
    const viewer = setup();
    await viewer.draw(null);
    viewer.header(1).click();
    viewer.window.getSelection()!.selectAllChildren(viewer.header(1));
    const click = (detail: number) =>
      viewer
        .header(1)
        .dispatchEvent(new viewer.window.MouseEvent('click', { bubbles: true, detail }));
    click(2);
    expect(viewer.sent.map((message) => message.query.sort)).toEqual([
      { column: 1, descending: false },
      { column: 1, descending: true },
    ]);
    // 見出しの文字をドラッグで選んだときは並べ替えない。
    click(1);
    expect(viewer.sent).toHaveLength(2);
  });

  test('列幅のつまみを押しても並べ替えない', async () => {
    const viewer = setup();
    await viewer.draw(null);
    viewer.header(0).querySelector<HTMLElement>('.csv-resize-handle')!.click();
    expect(viewer.sent).toEqual([]);
  });

  test('キーボードで並べ替えたあとも同じボタンにフォーカスが残る', async () => {
    const viewer = setup();
    await viewer.draw(null);
    const button = viewer.header(1).querySelector<HTMLElement>('.csv-sort-button')!;
    button.focus();
    button.click();
    expect(viewer.sent).toHaveLength(1);
    await viewer.draw(viewer.sent[0]!.query);
    expect(viewer.document.activeElement).toBe(viewer.header(1).querySelector('.csv-sort-button'));
  });

  test('先頭の行が入れ替わっても、列の書式は元の表の判定を使う', async () => {
    const viewer = setup();
    await viewer.draw(null, { csv: 'k,Qty\na,1234\nb,5678\n' });
    const numeric = viewer.document.querySelectorAll('td')[1]!.className;
    expect(numeric).toContain('csv-num');
    await viewer.draw(
      { sort: { column: 0, descending: true }, filters: [] },
      { csv: 'k,Qty\nz,n/a\ny,n/a\na,1234\n' },
    );
    expect(viewer.document.querySelectorAll('td')[5]!.className).toBe(numeric);
  });
});

describe('絞り込み', () => {
  test('入力が止まってから 1 回だけ送り、描き直しても入力欄を保つ', async () => {
    const viewer = setup();
    await viewer.draw(null);
    jest.useFakeTimers();
    viewer.filterButton(0).click();
    typeValue(viewer, 'a');
    const input = typeValue(viewer, 'ab');
    jest.runAllTimers();
    jest.useRealTimers();
    const filters = [{ column: 0, condition: 'contains', value: 'ab' }];
    expect(viewer.sent).toEqual([{ query: { sort: null, filters }, document: 1 }]);

    await viewer.draw({ filters }, { matched: 1000 });
    expect(viewer.popover()!.contains(input)).toBe(true);
    expect(viewer.document.activeElement).toBe(input);
    expect(viewer.filterButton(0).getAttribute('aria-pressed')).toBe('true');
    expect(viewer.document.getElementById('mmd-csv-status')!.textContent).toBe(
      '1,000 of 1,234 rows',
    );
  });

  test('日本語の変換中は送らない', async () => {
    const viewer = setup();
    await viewer.draw(null);
    jest.useFakeTimers();
    viewer.filterButton(0).click();
    const input = typeValue(viewer, 'とう', true);
    jest.runAllTimers();
    expect(viewer.sent).toEqual([]);
    input.value = '東';
    input.dispatchEvent(new viewer.window.Event('compositionend'));
    jest.runAllTimers();
    expect(viewer.sent[0]!.query.filters[0]!.value).toBe('東');
  });

  test('Enter は待たずに反映して閉じ、値の要らない条件は選んだ時点で送る', async () => {
    const viewer = setup();
    await viewer.draw(null);
    viewer.filterButton(1).click();
    const input = typeValue(viewer, '2');
    input.dispatchEvent(
      new viewer.window.KeyboardEvent('keydown', { key: 'Enter', bubbles: true }),
    );
    expect(viewer.popover()).toBeNull();
    expect(viewer.document.activeElement).toBe(viewer.filterButton(1));
    expect(viewer.sent).toHaveLength(1);

    viewer.filterButton(0).click();
    const menu = viewer.popover()!.querySelector('select')!;
    menu.value = 'blank';
    menu.dispatchEvent(new viewer.window.Event('change'));
    expect(viewer.sent[1]!.query.filters).toEqual([
      { column: 1, condition: 'contains', value: '2' },
      { column: 0, condition: 'blank', value: '' },
    ]);
  });

  test('バナーから解除すると、並べ替えを残して絞り込みだけを外す', async () => {
    const viewer = setup();
    const sort = { column: 0, descending: false };
    await viewer.draw({ sort, filters: [{ column: 1, condition: 'equals', value: '9' }] });
    const banner = viewer.document.getElementById('mmd-truncated-banner')!;
    expect(banner.style.display).toBe('flex');
    viewer.document.getElementById('mmd-csv-clear-btn')!.click();
    expect(viewer.sent[0]!.query).toEqual({ sort, filters: [] });
    await viewer.draw(viewer.sent[0]!.query);
    expect(banner.style.display).toBe('none');
  });

  test('別の文書やソース表示へ移ると窓を閉じる', async () => {
    const viewer = setup();
    await viewer.draw(null);
    viewer.filterButton(0).click();
    await viewer.draw(null, { docID: 2 });
    expect(viewer.popover()).toBeNull();
    viewer.filterButton(0).click();
    await viewer.draw(null, { docID: 2, mode: 'source' });
    expect(viewer.popover()).toBeNull();
  });
});

test('受け手の無いホスト(QuickLook)では操作を出さない', async () => {
  const viewer = loadViewerMain();
  await viewer.main.render(CSV, 'csv', ',');
  expect(viewer.document.querySelector('.csv-query-controls')).toBeNull();
});
