<script setup lang="ts">
import { computed } from "vue";

/** Coin shown next to the status tick; callers render it only for admins. */
const props = defineProps<{
  paidAt: string;
  paidBy?: { id: string; name: string } | null;
}>();

const { t, locale } = useI18n();

const title = computed(() => {
  const date = new Date(props.paidAt).toLocaleString(locale.value, { dateStyle: "short", timeStyle: "short" });
  return props.paidBy?.name
    ? t("appointment.paidBy", { name: props.paidBy.name, date })
    : t("appointment.paidOn", { date });
});
</script>

<template>
  <UIcon
    name="i-lucide-circle-euro"
    class="shrink-0 text-orange-600 dark:text-orange-400"
    role="img"
    :aria-label="t('appointment.paid')"
    :title="title"
  />
</template>
