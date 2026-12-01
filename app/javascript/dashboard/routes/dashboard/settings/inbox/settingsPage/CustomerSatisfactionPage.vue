<script setup>
import { reactive, onMounted, ref, defineProps, watch, computed } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAlert } from 'dashboard/composables';
import { useStore, useMapGetter } from 'dashboard/composables/store';
import { CSAT_DISPLAY_TYPES } from 'shared/constants/messages';

import WithLabel from 'v3/components/Form/WithLabel.vue';
import SectionLayout from 'dashboard/routes/dashboard/settings/account/components/SectionLayout.vue';
import CSATDisplayTypeSelector from './components/CSATDisplayTypeSelector.vue';
import Editor from 'dashboard/components-next/Editor/Editor.vue';
import FilterSelect from 'dashboard/components-next/filter/inputs/FilterSelect.vue';
import NextButton from 'dashboard/components-next/button/Button.vue';
import Switch from 'next/switch/Switch.vue';

const props = defineProps({
  inbox: { type: Object, required: true },
});

const { t } = useI18n();
const store = useStore();
const labels = useMapGetter('labels/getLabels');

const isUpdating = ref(false);
const selectedLabelValues = ref([]);
const currentLabel = ref('');

const state = reactive({
  csatSurveyEnabled: false,
  mode: 'link',
  inChatQuestion: '',
  waitMinutes: 5,
  displayType: 'emoji',
  message: '',
  surveyRuleOperator: 'contains',
});

const isInChat = computed(() => state.mode === 'in_chat');
const surveyModes = computed(() => [
  {
    value: 'link',
    label: t('INBOX_MGMT.CSAT.MODE.FORM'),
    timing: t('INBOX_MGMT.CSAT.MODE.AFTER_CLOSING'),
  },
  {
    value: 'in_chat',
    label: t('INBOX_MGMT.CSAT.MODE.IN_CHAT'),
    timing: t('INBOX_MGMT.CSAT.MODE.BEFORE_BOT_CLOSES'),
  },
]);
const validWaitMinutes = computed(
  () =>
    Number.isInteger(state.waitMinutes) &&
    state.waitMinutes >= 1 &&
    state.waitMinutes <= 1440
);

const filterTypes = [
  {
    label: t('INBOX_MGMT.CSAT.SURVEY_RULE.OPERATOR.CONTAINS'),
    value: 'contains',
  },
  {
    label: t('INBOX_MGMT.CSAT.SURVEY_RULE.OPERATOR.DOES_NOT_CONTAINS'),
    value: 'does_not_contain',
  },
];

const labelOptions = computed(() =>
  labels.value?.length
    ? labels.value
        .map(label => ({ label: label.title, value: label.title }))
        .filter(label => !selectedLabelValues.value.includes(label.value))
    : []
);

const initializeState = () => {
  if (!props.inbox) return;

  const { csat_survey_enabled, csat_config } = props.inbox;

  const {
    display_type: displayType = CSAT_DISPLAY_TYPES.EMOJI,
    message = '',
    survey_rules: surveyRules = {},
    mode = 'link',
    in_chat_enabled: inChatEnabled = false,
    in_chat_question: inChatQuestion = '',
    wait_minutes: waitMinutes = 5,
  } = csat_config || {};

  state.mode = mode;
  state.csatSurveyEnabled = isInChat.value
    ? inChatEnabled
    : !!csat_survey_enabled;
  state.inChatQuestion = inChatQuestion;
  state.waitMinutes = Number(waitMinutes);
  state.displayType = displayType;
  state.message = message;
  state.surveyRuleOperator = surveyRules.operator || 'contains';

  selectedLabelValues.value = Array.isArray(surveyRules.values)
    ? [...surveyRules.values]
    : [];
};

onMounted(() => {
  initializeState();
  if (!labels.value?.length) store.dispatch('labels/get');
});

watch(() => props.inbox, initializeState, { immediate: true });

const handleLabelSelect = value => {
  if (!value || selectedLabelValues.value.includes(value)) {
    return;
  }

  selectedLabelValues.value.push(value);
};

const updateDisplayType = type => {
  state.displayType = type;
};

const updateSurveyRuleOperator = operator => {
  state.surveyRuleOperator = operator;
};

const removeLabel = label => {
  const index = selectedLabelValues.value.indexOf(label);
  if (index !== -1) {
    selectedLabelValues.value.splice(index, 1);
  }
};

const updateInbox = async attributes => {
  const payload = {
    id: props.inbox.id,
    formData: false,
    ...attributes,
  };

  return store.dispatch('inboxes/updateInbox', payload);
};

const saveSettings = async () => {
  try {
    isUpdating.value = true;

    const csatConfig = {
      display_type: state.displayType,
      message: state.message,
      survey_rules: {
        operator: state.surveyRuleOperator,
        values: selectedLabelValues.value,
      },
    };

    if (props.inbox.in_chat_csat_available) {
      csatConfig.mode = state.mode;
      csatConfig.in_chat_enabled = isInChat.value && state.csatSurveyEnabled;
      csatConfig.in_chat_question = state.inChatQuestion;
      csatConfig.wait_minutes = validWaitMinutes.value ? state.waitMinutes : 5;
    }

    await updateInbox({
      csat_survey_enabled: !isInChat.value && state.csatSurveyEnabled,
      csat_config: csatConfig,
    });

    useAlert(t('INBOX_MGMT.CSAT.API.SUCCESS_MESSAGE'));
  } catch (error) {
    useAlert(t('INBOX_MGMT.CSAT.API.ERROR_MESSAGE'));
  } finally {
    isUpdating.value = false;
  }
};
</script>

<template>
  <div class="mx-8">
    <SectionLayout
      :title="$t('INBOX_MGMT.CSAT.TITLE')"
      :description="$t('INBOX_MGMT.CSAT.SUBTITLE')"
    >
      <template #headerActions>
        <div class="flex justify-end">
          <Switch v-model="state.csatSurveyEnabled" />
        </div>
      </template>

      <div class="grid gap-5">
        <fieldset
          v-if="state.csatSurveyEnabled && inbox.in_chat_csat_available"
          class="min-w-0"
        >
          <legend class="mb-1 text-sm font-medium leading-6 text-n-slate-12">
            {{ $t('INBOX_MGMT.CSAT.MODE.LABEL') }}
          </legend>
          <div class="mt-2 flex flex-wrap gap-x-6 gap-y-3">
            <label
              v-for="mode in surveyModes"
              :key="mode.value"
              class="flex w-56 max-w-full cursor-pointer items-center gap-3 rounded-lg px-4 py-2 outline outline-1 transition-colors"
              :class="
                state.mode === mode.value
                  ? 'outline-n-brand bg-n-brand/5'
                  : 'outline-n-weak bg-n-alpha-black2 hover:outline-n-strong'
              "
            >
              <input
                v-model="state.mode"
                class="m-0 size-4 shrink-0 accent-n-brand"
                type="radio"
                name="csat_mode"
                :aria-labelledby="`csat-mode-label-${mode.value}`"
                :aria-describedby="`csat-mode-timing-${mode.value}`"
                :value="mode.value"
              />
              <span class="text-sm font-medium leading-5 text-n-slate-12">
                <span :id="`csat-mode-label-${mode.value}`">{{
                  mode.label
                }}</span>
                <span
                  :id="`csat-mode-timing-${mode.value}`"
                  class="block text-xs font-normal leading-4 text-n-slate-11"
                >
                  {{ mode.timing }}
                </span>
              </span>
            </label>
          </div>
        </fieldset>

        <div v-if="state.csatSurveyEnabled && isInChat" class="grid gap-5">
          <WithLabel
            :label="$t('INBOX_MGMT.CSAT.IN_CHAT.QUESTION')"
            :help-message="$t('INBOX_MGMT.CSAT.IN_CHAT.QUESTION_HELP')"
            name="csat_question"
          >
            <textarea
              id="csat_question"
              v-model="state.inChatQuestion"
              :placeholder="inbox.default_in_chat_csat_question"
              maxlength="300"
              rows="3"
              class="w-full resize-y"
            />
          </WithLabel>
          <WithLabel
            :label="$t('INBOX_MGMT.CSAT.IN_CHAT.WAIT_MINUTES')"
            :help-message="$t('INBOX_MGMT.CSAT.IN_CHAT.WAIT_HELP')"
            name="csat_wait_minutes"
          >
            <input
              id="csat_wait_minutes"
              v-model.number="state.waitMinutes"
              type="number"
              min="1"
              max="1440"
              class="max-w-40"
            />
          </WithLabel>
          <p class="text-sm text-n-slate-11">
            {{ $t('INBOX_MGMT.CSAT.IN_CHAT.NOTE') }}
          </p>
        </div>

        <div v-else-if="state.csatSurveyEnabled" class="grid gap-5">
          <WithLabel
            :label="$t('INBOX_MGMT.CSAT.DISPLAY_TYPE.LABEL')"
            name="display_type"
          >
            <CSATDisplayTypeSelector
              :selected-type="state.displayType"
              @update="updateDisplayType"
            />
          </WithLabel>

          <WithLabel
            :label="$t('INBOX_MGMT.CSAT.MESSAGE.LABEL')"
            name="message"
          >
            <Editor
              v-model="state.message"
              :placeholder="$t('INBOX_MGMT.CSAT.MESSAGE.PLACEHOLDER')"
              :max-length="200"
              class="w-full"
            />
          </WithLabel>

          <WithLabel
            :label="$t('INBOX_MGMT.CSAT.SURVEY_RULE.LABEL')"
            name="survey_rule"
          >
            <div class="mb-4">
              <span
                class="inline-flex flex-wrap items-center gap-1.5 text-sm text-n-slate-12"
              >
                {{ $t('INBOX_MGMT.CSAT.SURVEY_RULE.DESCRIPTION_PREFIX') }}
                <FilterSelect
                  v-model="state.surveyRuleOperator"
                  variant="faded"
                  :options="filterTypes"
                  class="inline-flex shrink-0"
                  @update:model-value="updateSurveyRuleOperator"
                />
                {{ $t('INBOX_MGMT.CSAT.SURVEY_RULE.DESCRIPTION_SUFFIX') }}

                <NextButton
                  v-for="label in selectedLabelValues"
                  :key="label"
                  sm
                  faded
                  slate
                  trailing-icon
                  :label="label"
                  icon="i-lucide-x"
                  class="inline-flex shrink-0"
                  @click="removeLabel(label)"
                />
                <FilterSelect
                  v-model="currentLabel"
                  :options="labelOptions"
                  :label="$t('INBOX_MGMT.CSAT.SURVEY_RULE.SELECT_PLACEHOLDER')"
                  hide-label
                  variant="faded"
                  class="inline-flex shrink-0"
                  @update:model-value="handleLabelSelect"
                />
              </span>
            </div>
          </WithLabel>
          <p class="text-sm italic text-n-slate-11">
            {{ $t('INBOX_MGMT.CSAT.NOTE') }}
          </p>
        </div>
        <div>
          <NextButton
            type="submit"
            :label="$t('INBOX_MGMT.SETTINGS_POPUP.UPDATE')"
            :is-loading="isUpdating"
            :disabled="state.csatSurveyEnabled && isInChat && !validWaitMinutes"
            @click="saveSettings"
          />
        </div>
      </div>
    </SectionLayout>
  </div>
</template>
