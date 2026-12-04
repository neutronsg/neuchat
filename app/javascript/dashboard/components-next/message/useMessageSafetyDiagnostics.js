import { computed, shallowRef, watch } from 'vue';
import ConversationAPI from 'dashboard/api/conversations';
import { MESSAGE_TYPES, SENDER_TYPES } from './constants';

const isIncoming = message =>
  !message.private && message.messageType === MESSAGE_TYPES.INCOMING;

const botTrigger = message => {
  if (
    message.private ||
    message.messageType !== MESSAGE_TYPES.OUTGOING ||
    (message.sender?.type !== SENDER_TYPES.AGENT_BOT &&
      message.senderType !== 'AgentBot')
  )
    return null;
  return Number(message.contentAttributes?.botTriggerMessageId) || null;
};

export function useMessageSafetyDiagnostics(conversationKey, messages) {
  const diagnostics = shallowRef(new Map());
  const associations = computed(() => {
    const ids = new Set();
    const replies = new Map();
    messages.value.forEach(message => {
      if (isIncoming(message) && Number.isSafeInteger(message.id)) {
        ids.add(message.id);
      }
      const trigger = botTrigger(message);
      if (trigger) {
        ids.add(trigger);
        replies.set(trigger, message);
      }
    });
    return { ids: [...ids], replies };
  });
  const signature = computed(() =>
    associations.value.ids
      .map(id => `${id}:${associations.value.replies.get(id)?.id ?? ''}`)
      .join(',')
  );

  watch(
    [conversationKey, signature],
    ([scope], previous, onCleanup) => {
      if (scope !== previous?.[0] || !scope) diagnostics.value = new Map();
      if (!scope || !associations.value.ids.length) return;
      const conversationId = scope.split(':').at(-1);

      let active = true;
      const timers = [];
      onCleanup(() => {
        active = false;
        timers.forEach(clearTimeout);
      });

      const ids = associations.value.ids.filter(
        key => !diagnostics.value.has(key)
      );
      const read = async keys => {
        if (!keys.length) return;
        const batches = [];
        for (let offset = 0; offset < keys.length; offset += 100) {
          batches.push(keys.slice(offset, offset + 100));
        }
        const result = await Promise.allSettled(
          batches.map(batch =>
            ConversationAPI.getSafetyDiagnostics(conversationId, batch)
          )
        );
        if (!active) return;
        const next = new Map(diagnostics.value);
        result.forEach(({ status, value }, index) => {
          if (
            status !== 'fulfilled' ||
            !Array.isArray(value.data?.diagnostics)
          ) {
            batches[index].forEach(key => {
              if (!next.has(key)) next.set(key, null);
            });
            return;
          }
          batches[index].forEach(key => next.set(key, null));
          value.data.diagnostics.forEach(item =>
            next.set(item.message_id, item)
          );
        });
        diagnostics.value = next;
      };

      const recent = associations.value.ids.slice(-5);
      // Bot writes its final audit asynchronously around the reply.
      read([...new Set([...ids, ...recent])]).then(() => {
        if (!active) return;
        timers.push(
          setTimeout(async () => {
            await read(recent);
            const latest = recent.at(-1);
            if (
              active &&
              !associations.value.replies.has(latest) &&
              !diagnostics.value.get(latest)
            ) {
              timers.push(setTimeout(() => read([latest]), 10000));
            }
          }, 2000)
        );
      });
    },
    { immediate: true }
  );

  const placements = computed(() => {
    if (!conversationKey.value) return new Map();
    const result = new Map();
    const visible = new Set(messages.value.map(message => message.id));

    diagnostics.value.forEach((diagnostic, id) => {
      if (!diagnostic) return;
      const reply = associations.value.replies.get(id);
      const replyId = diagnostic.reply_id ?? reply?.id;
      const incomingVisible = visible.has(id);
      const replyVisible = visible.has(replyId);
      const onInput =
        incomingVisible && (diagnostic.stage === 'input' || !replyVisible);
      if (onInput) {
        result.set(id, { diagnostic });
        if (replyVisible) result.set(replyId, { target: id });
      } else if (replyVisible) {
        result.set(replyId, { diagnostic });
      }
    });
    return result;
  });

  return placements;
}
