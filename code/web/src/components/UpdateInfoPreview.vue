<script setup lang="ts">
import { computed } from 'vue'
import { parseContentBlocks } from '@/api/validation'

const props = defineProps<{ content: string }>()

// Parse per the product spec: lines starting with "## " (hash hash space) are
// sub-headings (prefix stripped for display); all other lines are normal text.
const blocks = computed(() => parseContentBlocks(props.content))
</script>

<template>
  <div class="preview">
    <template v-if="content.trim() === ''">
      <span class="muted empty">（无内容）</span>
    </template>
    <template v-for="(b, i) in blocks" :key="i">
      <div v-if="b.heading" class="ph">{{ b.text }}</div>
      <div v-else class="pt" :class="{ blank: b.text === '' }">{{ b.text || '\u00A0' }}</div>
    </template>
  </div>
</template>

<style scoped>
.preview {
  background: #fff;
  border: 1px solid var(--border);
  border-radius: var(--radius);
  padding: 12px 14px;
  min-height: 120px;
  font-size: 13px;
}

.empty {
  font-style: italic;
}

.ph {
  font-weight: 600;
  margin: 10px 0 4px;
  color: var(--text);
}

.ph:first-child {
  margin-top: 0;
}

.pt {
  color: #374151;
  white-space: pre-wrap;
}

.pt.blank {
  height: 6px;
}
</style>
