import { describe, expect, it } from 'vitest'
import { mount } from '@vue/test-utils'
import { nextTick } from 'vue'
import BaseModal from './BaseModal.vue'

describe('BaseModal', () => {
  it('emits close when the overlay is clicked by default', async () => {
    const wrapper = mount(BaseModal)

    wrapper.find('.overlay').element.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    await nextTick()

    expect(wrapper.emitted('close')).toHaveLength(1)
  })

  it('does not emit close from overlay clicks when disabled', async () => {
    const wrapper = mount(BaseModal, {
      props: {
        closeOnOverlay: false,
      },
    })

    wrapper.find('.overlay').element.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    await nextTick()

    expect(wrapper.emitted('close')).toBeUndefined()
  })

  it('still emits close from the close button when overlay close is disabled', async () => {
    const wrapper = mount(BaseModal, {
      props: {
        closeOnOverlay: false,
      },
    })

    await wrapper.find('button').trigger('click')

    expect(wrapper.emitted('close')).toHaveLength(1)
  })
})
