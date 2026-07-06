import { describe, it, expect } from 'vitest'
import {
  isLowerHexMd5,
  isYyyymmdd,
  isBinName,
  isJsonName,
  validateEntry,
  normalizeUpdateInfoFileName,
  suggestUpdateInfoName,
  emptyUpdateInfoContent,
  langHasAnyField,
  langIsComplete,
  missingRequiredLanguages,
  filledLanguages,
  buildUpdateInfoPayload,
  parseContentBlocks,
} from './validation'
import type { FirmwareEntry, UpdateInfoContent } from './types'

const VALID_MD5 = 'd41d8cd98f00b204e9800998ecf8427e'

function entry(over: Partial<FirmwareEntry> = {}): FirmwareEntry {
  return { latest: '20240101', url: 'fw.bin', md5: VALID_MD5, ...over }
}

function withLang(
  base: UpdateInfoContent,
  lang: string,
  fields: Partial<Record<'version' | 'date' | 'title' | 'content', string>>,
): UpdateInfoContent {
  const c = JSON.parse(JSON.stringify(base)) as UpdateInfoContent
  for (const [k, v] of Object.entries(fields)) {
    ;(c as any)[k][lang] = v
  }
  return c
}

function fullLang(c: UpdateInfoContent, lang: string): UpdateInfoContent {
  return withLang(c, lang, {
    version: '1.0.0',
    date: '20240101',
    title: 'T',
    content: 'body',
  })
}

describe('format validators', () => {
  it('isLowerHexMd5 accepts 32 lowercase hex', () => {
    expect(isLowerHexMd5(VALID_MD5)).toBe(true)
  })
  it('isLowerHexMd5 rejects uppercase / wrong length / non-hex', () => {
    expect(isLowerHexMd5(VALID_MD5.toUpperCase())).toBe(false)
    expect(isLowerHexMd5('abc')).toBe(false)
    expect(isLowerHexMd5('z'.repeat(32))).toBe(false)
    expect(isLowerHexMd5(VALID_MD5 + 'a')).toBe(false)
  })

  it('isYyyymmdd accepts exactly 8 digits, rejects otherwise', () => {
    expect(isYyyymmdd('20240101')).toBe(true)
    expect(isYyyymmdd('2024010')).toBe(false)
    expect(isYyyymmdd('202401012')).toBe(false)
    expect(isYyyymmdd('2024-01-01')).toBe(false)
  })

  it('isBinName / isJsonName are case-insensitive on suffix', () => {
    expect(isBinName('a.bin')).toBe(true)
    expect(isBinName('a.BIN')).toBe(true)
    expect(isBinName('a.json')).toBe(false)
    expect(isJsonName('a.json')).toBe(true)
    expect(isJsonName('a.JSON')).toBe(true)
    expect(isJsonName('a.bin')).toBe(false)
  })
})

describe('validateEntry', () => {
  const exists = () => false
  it('passes for a well-formed create entry', () => {
    expect(
      validateEntry({ mode: 'create', device: 'D', variant: 'V', entry: entry(), exists }),
    ).toBeNull()
  })
  it('rejects missing device/variant on create', () => {
    expect(
      validateEntry({ mode: 'create', device: '', variant: 'V', entry: entry(), exists }),
    ).toMatch(/设备名/)
    expect(
      validateEntry({ mode: 'create', device: 'D', variant: '', entry: entry(), exists }),
    ).toMatch(/变体名/)
  })
  it('rejects duplicate device/variant on create', () => {
    expect(
      validateEntry({ mode: 'create', device: 'D', variant: 'V', entry: entry(), exists: () => true }),
    ).toMatch(/已存在/)
  })
  it('does not check device/variant on edit', () => {
    expect(
      validateEntry({ mode: 'edit', device: '', variant: '', entry: entry(), exists: () => true }),
    ).toBeNull()
  })
  it('rejects bad latest / url / md5 / updateInfoFile', () => {
    expect(
      validateEntry({ mode: 'edit', device: 'D', variant: 'V', entry: entry({ latest: 'x' }), exists }),
    ).toMatch(/latest/)
    expect(
      validateEntry({ mode: 'edit', device: 'D', variant: 'V', entry: entry({ url: '' }), exists }),
    ).toMatch(/url/)
    expect(
      validateEntry({ mode: 'edit', device: 'D', variant: 'V', entry: entry({ url: 'fw.txt' }), exists }),
    ).toMatch(/\.bin/)
    expect(
      validateEntry({ mode: 'edit', device: 'D', variant: 'V', entry: entry({ md5: 'BAD' }), exists }),
    ).toMatch(/md5/)
    expect(
      validateEntry({
        mode: 'edit',
        device: 'D',
        variant: 'V',
        entry: entry({ updateInfoFile: 'note.txt' }),
        exists,
      }),
    ).toMatch(/\.json/)
  })
  it('accepts an empty optional updateInfoFile', () => {
    expect(
      validateEntry({
        mode: 'edit',
        device: 'D',
        variant: 'V',
        entry: entry({ updateInfoFile: '' }),
        exists,
      }),
    ).toBeNull()
  })
})

describe('updateInfo file-name helpers', () => {
  it('normalizeUpdateInfoFileName appends .json when missing', () => {
    expect(normalizeUpdateInfoFileName('note')).toBe('note.json')
    expect(normalizeUpdateInfoFileName('note.json')).toBe('note.json')
    expect(normalizeUpdateInfoFileName('  note  ')).toBe('note.json')
    expect(normalizeUpdateInfoFileName('')).toBe('')
  })
  it('suggestUpdateInfoName swaps .bin for .json', () => {
    expect(suggestUpdateInfoName('fw.bin')).toBe('fw.json')
    expect(suggestUpdateInfoName('fw.BIN')).toBe('fw.json')
  })
})

describe('language completeness', () => {
  it('langHasAnyField / langIsComplete reflect filled fields', () => {
    const base = emptyUpdateInfoContent()
    expect(langHasAnyField(base, 'en_US')).toBe(false)
    const partial = withLang(base, 'en_US', { title: 'Hi' })
    expect(langHasAnyField(partial, 'en_US')).toBe(true)
    expect(langIsComplete(partial, 'en_US')).toBe(false)
    expect(langIsComplete(fullLang(base, 'en_US'), 'en_US')).toBe(true)
  })

  it('missingRequiredLanguages flags incomplete required langs', () => {
    const base = emptyUpdateInfoContent()
    expect(missingRequiredLanguages(base).sort()).toEqual(['en_US', 'zh_CN'])
    const onlyEn = fullLang(base, 'en_US')
    expect(missingRequiredLanguages(onlyEn)).toEqual(['zh_CN'])
    let both = fullLang(base, 'en_US')
    both = fullLang(both, 'zh_CN')
    expect(missingRequiredLanguages(both)).toEqual([])
  })

  it('filledLanguages lists every lang with content', () => {
    let c = emptyUpdateInfoContent()
    c = withLang(c, 'ja', { content: 'x' })
    c = withLang(c, 'fr', { version: '1' })
    expect(filledLanguages(c).sort()).toEqual(['fr', 'ja'])
  })
})

describe('buildUpdateInfoPayload', () => {
  it('drops empty languages but always keeps required ones', () => {
    let c = emptyUpdateInfoContent()
    c = fullLang(c, 'ja')
    const payload = buildUpdateInfoPayload(c)
    // required langs present even though empty
    expect(payload.title).toHaveProperty('en_US')
    expect(payload.title).toHaveProperty('zh_CN')
    // filled non-required lang preserved
    expect(payload.title.ja).toBe('T')
    // an unfilled non-required lang is dropped
    expect(payload.title).not.toHaveProperty('fr')
  })

  it('required langs default to empty strings when unfilled', () => {
    const payload = buildUpdateInfoPayload(emptyUpdateInfoContent())
    expect(payload.version.en_US).toBe('')
    expect(payload.content.zh_CN).toBe('')
  })
})

describe('parseContentBlocks', () => {
  it('marks "## " lines as headings (prefix stripped) and others as text', () => {
    const blocks = parseContentBlocks('intro\n## Heading\nbody')
    expect(blocks).toEqual([
      { heading: false, text: 'intro' },
      { heading: true, text: 'Heading' },
      { heading: false, text: 'body' },
    ])
  })
  it('does not treat "##" without trailing space as a heading', () => {
    const blocks = parseContentBlocks('##NotHeading')
    expect(blocks).toEqual([{ heading: false, text: '##NotHeading' }])
  })
  it('preserves empty lines as empty text blocks', () => {
    expect(parseContentBlocks('a\n\nb')).toEqual([
      { heading: false, text: 'a' },
      { heading: false, text: '' },
      { heading: false, text: 'b' },
    ])
  })
})
