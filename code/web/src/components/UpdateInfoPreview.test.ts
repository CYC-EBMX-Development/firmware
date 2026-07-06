import { describe, it, expect } from 'vitest'
import { mount } from '@vue/test-utils'
import UpdateInfoPreview from './UpdateInfoPreview.vue'

describe('UpdateInfoPreview', () => {
  it('shows an empty placeholder when content is blank', () => {
    const w = mount(UpdateInfoPreview, { props: { content: '   ' } })
    expect(w.find('.empty').exists()).toBe(true)
    expect(w.find('.ph').exists()).toBe(false)
  })

  it('renders "## " lines as headings and others as text', () => {
    const w = mount(UpdateInfoPreview, {
      props: { content: 'intro\n## Section\ndetail' },
    })
    const headings = w.findAll('.ph')
    expect(headings).toHaveLength(1)
    expect(headings[0].text()).toBe('Section')

    const texts = w.findAll('.pt').map((n) => n.text())
    expect(texts).toContain('intro')
    expect(texts).toContain('detail')
  })
})
