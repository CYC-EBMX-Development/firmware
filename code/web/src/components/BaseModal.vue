<script setup lang="ts">
const props = withDefaults(
  defineProps<{
    title?: string
    wide?: boolean
    closeOnOverlay?: boolean
  }>(),
  {
    closeOnOverlay: true,
  },
)
const emit = defineEmits<{ (e: 'close'): void }>()

function onOverlayClick(event: MouseEvent) {
  if (event.target !== event.currentTarget || props.closeOnOverlay === false) {
    return
  }
  emit('close')
}
</script>

<template>
  <div class="overlay" @click="onOverlayClick">
    <div class="modal panel" :class="{ wide }">
      <header class="modal-head">
        <h3>{{ title }}</h3>
        <button class="ghost" @click="emit('close')">✕</button>
      </header>
      <div class="modal-body">
        <slot />
      </div>
      <footer v-if="$slots.footer" class="modal-foot">
        <slot name="footer" />
      </footer>
    </div>
  </div>
</template>

<style scoped>
.overlay {
  position: fixed;
  inset: 0;
  background: rgba(15, 23, 42, 0.45);
  display: flex;
  align-items: flex-start;
  justify-content: center;
  padding: 48px 16px;
  z-index: 900;
  overflow-y: auto;
}

.modal {
  width: 100%;
  max-width: 520px;
  display: flex;
  flex-direction: column;
  max-height: calc(100vh - 96px);
}

.modal.wide {
  max-width: 920px;
}

.modal-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 14px 18px;
  border-bottom: 1px solid var(--border);
}

.modal-head h3 {
  margin: 0;
  font-size: 16px;
}

.modal-body {
  padding: 18px;
  overflow-y: auto;
}

.modal-foot {
  padding: 14px 18px;
  border-top: 1px solid var(--border);
  display: flex;
  justify-content: flex-end;
  gap: 10px;
}
</style>
