<script setup>
import { computed } from 'vue';
import { useI18n } from 'vue-i18n';
import Icon from 'next/icon/Icon.vue';
import { messageTimestamp } from 'shared/helpers/timeHelper';

const props = defineProps({
  id: { type: Number, required: true },
  diagnostic: { type: Object, required: true },
  expanded: { type: Boolean, default: false },
});
const emit = defineEmits(['toggle']);
const { t } = useI18n();
const translate = (field, value) =>
  // The diagnostics endpoint returns these enumerated fields.
  // eslint-disable-next-line @intlify/vue-i18n/no-dynamic-keys
  t(`CONVERSATION.SAFETY_DIAGNOSTICS.${field}.${value}`);

const status = computed(() => {
  const { status: result, stage } = props.diagnostic;
  return translate(
    'STATUS',
    result === 'blocked' && stage ? `${stage}_blocked` : result
  );
});
const summary = computed(() => {
  const { source, stage, status: result, reason } = props.diagnostic;
  return [
    source && translate('SOURCE', source),
    result !== 'blocked' && source && translate('STAGE', stage || 'unknown'),
    reason && translate('REASON', reason),
  ]
    .filter(Boolean)
    .join(' · ');
});
const timestamp = computed(() => {
  const time = Date.parse(props.diagnostic.created_at);
  return Number.isFinite(time)
    ? messageTimestamp(time / 1000, 'LLL d, h:mm a')
    : null;
});
</script>

<template>
  <div
    class="mb-2"
    :class="
      diagnostic.status === 'blocked' ? 'text-n-amber-12' : 'text-n-slate-11'
    "
    :data-safety-status="diagnostic.status"
    :data-safety-source="diagnostic.source"
    :data-safety-stage="diagnostic.stage"
  >
    <div class="flex items-center gap-2 font-semibold">
      <Icon
        :icon="
          diagnostic.status === 'blocked'
            ? 'i-lucide-shield-alert'
            : 'i-lucide-shield'
        "
        class="size-4 shrink-0"
        aria-hidden="true"
      />
      <span>{{ status }}</span>
    </div>
    <p v-if="summary" class="mb-0 mt-0.5 text-xs">{{ summary }}</p>
  </div>
  <slot />
  <button
    :id="`message-safety-toggle-${id}`"
    type="button"
    class="ms-auto mt-1 flex min-h-11 items-center gap-1 rounded px-2 text-xs font-medium text-n-slate-12 hover:bg-n-alpha-2 focus-visible:ring-2 focus-visible:ring-n-brand"
    :aria-expanded="expanded"
    :aria-controls="`message-safety-details-${id}`"
    @click="emit('toggle')"
  >
    {{
      expanded
        ? $t('CONVERSATION.SAFETY_DIAGNOSTICS.HIDE')
        : $t('CONVERSATION.SAFETY_DIAGNOSTICS.SHOW')
    }}
    <Icon
      :icon="expanded ? 'i-lucide-chevron-up' : 'i-lucide-chevron-down'"
      class="size-3.5"
      aria-hidden="true"
    />
  </button>
  <dl
    v-show="expanded"
    :id="`message-safety-details-${id}`"
    class="grid grid-cols-[auto_minmax(0,1fr)] gap-x-3 gap-y-1.5 border-t border-n-container pt-3 text-xs"
  >
    <dt class="text-n-slate-11">
      {{ $t('CONVERSATION.SAFETY_DIAGNOSTICS.MODEL') }}
    </dt>
    <dd class="m-0">
      {{ translate('MODEL_STATE', diagnostic.model_attempted ?? 'unknown') }}
    </dd>
    <dt class="text-n-slate-11">
      {{ $t('CONVERSATION.SAFETY_DIAGNOSTICS.REPLY') }}
    </dt>
    <dd class="m-0">
      {{ translate('REPLY_STATE', diagnostic.reply_status || 'unknown') }}
    </dd>
    <template v-if="diagnostic.mode">
      <dt class="text-n-slate-11">
        {{ $t('CONVERSATION.SAFETY_DIAGNOSTICS.MODE') }}
      </dt>
      <dd class="m-0">{{ translate('MODES', diagnostic.mode) }}</dd>
    </template>
    <template v-if="diagnostic.policy_version">
      <dt class="text-n-slate-11">
        {{ $t('CONVERSATION.SAFETY_DIAGNOSTICS.POLICY') }}
      </dt>
      <dd class="m-0 break-all">
        <code>{{ diagnostic.policy_version }}</code>
      </dd>
    </template>
    <dt class="text-n-slate-11">
      {{ $t('CONVERSATION.SAFETY_DIAGNOSTICS.MESSAGE_ID') }}
    </dt>
    <dd class="m-0 tabular-nums">{{ diagnostic.message_id }}</dd>
    <template v-if="timestamp">
      <dt class="text-n-slate-11">
        {{ $t('CONVERSATION.SAFETY_DIAGNOSTICS.TIME') }}
      </dt>
      <dd class="m-0">{{ timestamp }}</dd>
    </template>
  </dl>
</template>
