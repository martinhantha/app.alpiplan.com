<script setup lang="ts">
import { computed, onMounted, reactive, ref, watch } from "vue";
import { $fetch } from "ofetch";
import { quickCaptureModalUi } from "../utils/quick-capture-modal-ui";

interface AppointmentListItem {
  id: string;
  startsAt: string;
  endsAt: string;
  status: "draft" | "confirmed" | "completed" | "cancelled";
  version: number;
  appointmentContactText: string | null;
  appointmentPhoneRaw?: string | null;
  appointmentPhoneE164?: string | null;
  unstructuredNote?: string | null;
  draftReminderAt?: string | null;
  draftReminderText?: string | null;
  teacher: { id: string; displayName: string } | null;
  teachers?: { id: string; displayName: string }[] | null;
  resource: { id: string; name: string; capacity: number } | null;
  lessonType: { id: string; name: string; defaultDurationMin: number | null } | null;
  customer: {
    id: string;
    displayName: string;
    phones?: { e164: string | null; raw: string | null; isPrimary: boolean }[];
  } | null;
}

interface Pagination {
  page: number;
  pageSize: number;
  total: number;
  totalPages: number;
}

const { primaryTenant, teacherLabel, canManageTenant, canPlanAllAppointments, canAccessWorkspace } = useAuth();
const { appointmentStatusLabel, appointmentStatusColor } = useAppointmentStatus();
const { t, intlLocale } = useAppLocale();

interface SchedulingOptions {
  teachers: { id: string; displayName: string }[];
  lessonTypes: { id: string; name: string }[];
}

const appointments = ref<AppointmentListItem[]>([]);
const pagination = ref<Pagination>({ page: 1, pageSize: 25, total: 0, totalPages: 1 });
const options = ref<SchedulingOptions | null>(null);
const loading = ref(false);
const error = ref("");
const savingId = ref("");
const filterOpen = ref(false);
const infoAppointment = ref<AppointmentListItem | null>(null);
const infoOpen = computed({
  get: () => Boolean(infoAppointment.value),
  set: (open: boolean) => {
    if (!open) infoAppointment.value = null;
  },
});
const quickOpen = ref(false);
const editingAppointment = ref<AppointmentListItem | null>(null);

function toDateInputValue(date: Date): string {
  const year = date.getFullYear();
  const month = String(date.getMonth() + 1).padStart(2, "0");
  const day = String(date.getDate()).padStart(2, "0");
  return `${year}-${month}-${day}`;
}

function currentMonthRange() {
  const now = new Date();
  return {
    from: toDateInputValue(new Date(now.getFullYear(), now.getMonth(), 1)),
    to: toDateInputValue(now),
  };
}

function lastMonthRange() {
  const now = new Date();
  const from = new Date(now.getFullYear(), now.getMonth() - 1, 1);
  const to = new Date(now.getFullYear(), now.getMonth(), 0);
  return {
    from: toDateInputValue(from),
    to: toDateInputValue(to),
  };
}

function currentYearRange() {
  const now = new Date();
  return {
    from: `${now.getFullYear()}-01-01`,
    to: toDateInputValue(now),
  };
}

function lastYearRange() {
  const year = new Date().getFullYear() - 1;
  return {
    from: `${year}-01-01`,
    to: `${year}-12-31`,
  };
}

const initialRange = currentMonthRange();
const filters = reactive({
  q: "",
  teacherId: "",
  lessonTypeId: "",
  status: "completed,cancelled",
  from: initialRange.from,
  to: initialRange.to,
});
const page = ref(1);
const pageSize = ref(25);

const filterAutoApply = useFilterAutoApply(
  () => [filters.q, filters.teacherId, filters.lessonTypeId, filters.status, filters.from, filters.to],
  applyFilters,
  () => canLoad.value,
);

const statusOptions = computed(() => [
  { value: "completed,cancelled", label: t("archive.all") },
  { value: "completed", label: t("archive.onlyDone") },
  { value: "cancelled", label: t("archive.onlyCancelled") },
]);

/** Einheitliche Höhe für Suche, Select und Datum im Filter. */
const filterControlUi = { base: "min-h-10 py-2.5" };
const filterSelectUi = { base: "min-h-10 w-full" };

// USelect (Reka UI) does not accept "" as an item value, so "Alle" uses a sentinel.
const ALL_FILTER_VALUE = "__all";

const teacherFilterItems = computed(() => [
  { label: t("appointments.allTeachers", { teacher: teacherLabel.value }), value: ALL_FILTER_VALUE },
  ...(options.value?.teachers ?? []).map((teacher) => ({
    label: teacher.displayName,
    value: teacher.id,
  })),
]);

const lessonTypeFilterItems = computed(() => [
  { label: t("appointments.allLessonTypes"), value: ALL_FILTER_VALUE },
  ...(options.value?.lessonTypes ?? []).map((lessonType) => ({
    label: lessonType.name,
    value: lessonType.id,
  })),
]);

const teacherFilterModel = computed({
  get: () => filters.teacherId || ALL_FILTER_VALUE,
  set: (value: string) => {
    filters.teacherId = value === ALL_FILTER_VALUE ? "" : value;
  },
});

const lessonTypeFilterModel = computed({
  get: () => filters.lessonTypeId || ALL_FILTER_VALUE,
  set: (value: string) => {
    filters.lessonTypeId = value === ALL_FILTER_VALUE ? "" : value;
  },
});

const canLoad = computed(() => Boolean(primaryTenant.value?.tenantId));

const activeFilterCount = computed(() => {
  let n = 0;
  if (filters.q) n += 1;
  if (filters.teacherId) n += 1;
  if (filters.lessonTypeId) n += 1;
  if (filters.status !== "completed,cancelled") n += 1;
  if (filters.from) n += 1;
  if (filters.to) n += 1;
  return n;
});

const rangeLabel = computed(() => {
  if (!pagination.value.total) return t("appointments.zero");
  const start = (pagination.value.page - 1) * pagination.value.pageSize + 1;
  const end = Math.min(pagination.value.page * pagination.value.pageSize, pagination.value.total);
  return t("appointments.range", { start, end, total: pagination.value.total });
});

function openAppointmentInfo(appointment: AppointmentListItem) {
  infoAppointment.value = appointment;
}

function editFromInfo() {
  const appointment = infoAppointment.value;
  infoAppointment.value = null;
  if (!appointment) return;
  editingAppointment.value = appointment;
  quickOpen.value = true;
}

function closeQuickCapture() {
  quickOpen.value = false;
  editingAppointment.value = null;
}

watch(quickOpen, (open) => {
  if (!open) editingAppointment.value = null;
});

async function onAppointmentSaved() {
  closeQuickCapture();
  await loadArchive();
}

function appointmentTitle(appointment: AppointmentListItem) {
  return appointment.customer?.displayName || appointment.appointmentContactText || t("appointments.noContact");
}

function formatDateTime(value: string) {
  return new Intl.DateTimeFormat(intlLocale.value, {
    weekday: "short",
    day: "2-digit",
    month: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
  }).format(new Date(value));
}

function toIsoDateStart(dateValue: string) {
  return new Date(`${dateValue}T00:00:00`).toISOString();
}

function toIsoDateEndExclusive(dateValue: string) {
  const end = new Date(`${dateValue}T00:00:00`);
  end.setDate(end.getDate() + 1);
  return end.toISOString();
}

async function loadArchive() {
  if (!primaryTenant.value?.tenantId) {
    appointments.value = [];
    return;
  }
  filterAutoApply.markApplied();
  loading.value = true;
  error.value = "";
  try {
    const response = await $fetch<{ data: AppointmentListItem[]; pagination: Pagination }>(
      `/api/v1/tenants/${primaryTenant.value.tenantId}/appointments`,
      {
        credentials: "include",
        query: {
          q: filters.q || undefined,
          teacherId: filters.teacherId || undefined,
          lessonTypeId: filters.lessonTypeId || undefined,
          status: filters.status,
          from: filters.from ? toIsoDateStart(filters.from) : undefined,
          to: filters.to ? toIsoDateEndExclusive(filters.to) : undefined,
          page: page.value,
          pageSize: pageSize.value,
          sort: "desc",
        },
      },
    );
    appointments.value = response.data;
    pagination.value = response.pagination;
  } catch (e: unknown) {
    const err = e as { data?: { data?: { message?: string }; message?: string }; statusMessage?: string };
    error.value = err.data?.data?.message || err.data?.message || err.statusMessage || "Archiv konnte nicht geladen werden";
  } finally {
    loading.value = false;
  }
}

function applyFilters() {
  page.value = 1;
  loadArchive();
}

function applyDatePreset(preset: "currentMonth" | "lastMonth" | "currentYear" | "lastYear") {
  const ranges = {
    currentMonth: currentMonthRange,
    lastMonth: lastMonthRange,
    currentYear: currentYearRange,
    lastYear: lastYearRange,
  };
  const range = ranges[preset]();
  filters.from = range.from;
  filters.to = range.to;
  applyFilters();
}

const activeDatePreset = computed(() => {
  const presets = {
    currentMonth: currentMonthRange(),
    lastMonth: lastMonthRange(),
    currentYear: currentYearRange(),
    lastYear: lastYearRange(),
  };
  return (
    (Object.keys(presets) as Array<keyof typeof presets>).find(
      (key) => filters.from === presets[key].from && filters.to === presets[key].to,
    ) ?? ""
  );
});

async function loadOptions() {
  if (!primaryTenant.value?.tenantId) return;
  options.value = await $fetch<SchedulingOptions>(
    `/api/v1/tenants/${primaryTenant.value.tenantId}/scheduling/options`,
    { credentials: "include" },
  );
}

function resetFilters() {
  const range = currentMonthRange();
  filters.q = "";
  filters.teacherId = "";
  filters.lessonTypeId = "";
  filters.status = "completed,cancelled";
  filters.from = range.from;
  filters.to = range.to;
  page.value = 1;
  loadArchive();
}

async function reactivateAppointment(appointment: AppointmentListItem) {
  if (!primaryTenant.value?.tenantId) return;
  savingId.value = appointment.id;
  error.value = "";
  try {
    await $fetch(`/api/v1/tenants/${primaryTenant.value.tenantId}/appointments/${appointment.id}`, {
      method: "PATCH",
      credentials: "include",
      body: { status: "confirmed" },
      headers: { "If-Match": String(appointment.version) },
    });
    await loadArchive();
  } catch (e: unknown) {
    const err = e as { data?: { data?: { message?: string }; message?: string }; statusMessage?: string };
    error.value = err.data?.data?.message || err.data?.message || err.statusMessage || t("archive.reactivateFailed");
  } finally {
    savingId.value = "";
  }
}

async function deleteAppointment(appointment: AppointmentListItem) {
  if (!primaryTenant.value?.tenantId) return;
  if (!confirm(t("appointments.deleteConfirm", { title: appointmentTitle(appointment) }))) return;
  savingId.value = appointment.id;
  error.value = "";
  try {
    await $fetch(`/api/v1/tenants/${primaryTenant.value.tenantId}/appointments/${appointment.id}`, {
      method: "DELETE",
      credentials: "include",
    });
    await loadArchive();
  } catch (e: unknown) {
    const err = e as { data?: { data?: { message?: string }; message?: string }; statusMessage?: string };
    error.value =
      err.data?.data?.message || err.data?.message || err.statusMessage || t("appointments.deleteFailed");
  } finally {
    savingId.value = "";
  }
}

function goToPage(target: number) {
  const next = Math.max(1, Math.min(pagination.value.totalPages, target));
  if (next === page.value) return;
  page.value = next;
  loadArchive();
}

watch(pageSize, () => {
  page.value = 1;
  loadArchive();
});

/** Sticky page header that shrinks once the user scrolls. */
const headerCompact = useCompactOnScroll();

onMounted(async () => {
  await loadOptions();
  await loadArchive();
  filterAutoApply.start();
});

useAppointmentListSync(loadArchive);

watch(
  () => primaryTenant.value?.tenantId,
  async () => {
    page.value = 1;
    await loadOptions();
    await loadArchive();
  },
);
</script>

<template>
  <div>
    <!-- Sticky bar over the full content width (right of the sidebar), flush with the top, like on the appointments page. -->
    <div
      class="sticky top-[var(--app-header-h,0px)] z-[9] bg-neutral-50/95 backdrop-blur-xl backdrop-saturate-150 dark:bg-neutral-950/95 transition-[box-shadow,border-color] duration-200 border-b"
      :class="headerCompact ? 'border-neutral-200/80 shadow-sm dark:border-neutral-800' : 'border-transparent'"
    >
    <UContainer
      class="flex items-center justify-between gap-3 flex-wrap transition-[padding] duration-200"
      :class="headerCompact ? 'py-1.5 sm:py-2' : 'pt-8 pb-4'"
    >
      <div class="min-w-0">
        <p v-show="!headerCompact" class="text-sm text-muted font-medium">{{ t("archive.breadcrumb") }}</p>
        <h1
          class="font-display transition-[font-size,line-height] duration-200"
          :class="headerCompact ? 'text-xl sm:text-2xl' : 'text-3xl sm:text-4xl'"
        >
          {{ t("archive.title") }}
          <span class="ml-2 text-sm font-normal text-neutral-500">({{ pagination.total }})</span>
        </h1>
        <p v-if="!canManageTenant" v-show="!headerCompact" class="mt-1 text-sm text-neutral-500">
          {{ canPlanAllAppointments ? "" : t("appointments.ownOnly") }}{{ t("appointments.deleteAdminOnly") }}
        </p>
      </div>
      <UButton
        variant="outline"
        color="neutral"
        icon="i-lucide-filter"
        :aria-label="t('common.filter')"
        :title="t('common.filter')"
        @click="filterOpen = !filterOpen"
      >
        <span class="hidden sm:inline">{{ t("common.filter") }}</span>
        <UBadge v-if="activeFilterCount" color="primary" variant="subtle" class="sm:ml-1">
          {{ activeFilterCount }}
        </UBadge>
        <UIcon
          :name="filterOpen ? 'i-lucide-chevron-up' : 'i-lucide-chevron-down'"
          class="ml-1 size-4 hidden sm:inline-flex"
        />
      </UButton>
    </UContainer>
    </div>

    <UContainer class="pt-5 pb-8 space-y-5">
    <div class="flex flex-wrap items-center gap-2">
      <UButton
        size="sm"
        :variant="activeDatePreset === 'currentMonth' ? 'soft' : 'outline'"
        :color="activeDatePreset === 'currentMonth' ? 'primary' : 'neutral'"
        @click="applyDatePreset('currentMonth')"
      >
        {{ t("archive.thisMonth") }}
      </UButton>
      <UButton
        size="sm"
        :variant="activeDatePreset === 'lastMonth' ? 'soft' : 'outline'"
        :color="activeDatePreset === 'lastMonth' ? 'primary' : 'neutral'"
        @click="applyDatePreset('lastMonth')"
      >
        {{ t("archive.lastMonth") }}
      </UButton>
      <UButton
        size="sm"
        :variant="activeDatePreset === 'currentYear' ? 'soft' : 'outline'"
        :color="activeDatePreset === 'currentYear' ? 'primary' : 'neutral'"
        @click="applyDatePreset('currentYear')"
      >
        {{ t("archive.thisYear") }}
      </UButton>
      <UButton
        size="sm"
        :variant="activeDatePreset === 'lastYear' ? 'soft' : 'outline'"
        :color="activeDatePreset === 'lastYear' ? 'primary' : 'neutral'"
        @click="applyDatePreset('lastYear')"
      >
        {{ t("archive.lastYear") }}
      </UButton>
    </div>

    <UAlert
      v-if="error"
      color="error"
      variant="soft"
      icon="i-lucide-circle-alert"
      :title="error"
    />

    <UCard v-if="filterOpen">
      <template #header>
        <div class="flex items-center justify-between gap-3">
          <h2 class="font-medium">{{ t("common.filter") }}</h2>
          <UButton size="xs" variant="ghost" color="neutral" icon="i-lucide-x" @click="filterOpen = false" />
        </div>
      </template>
      <div class="grid gap-x-4 gap-y-4 sm:grid-cols-2 lg:grid-cols-3">
        <UFormField :label="t('common.searchLabel')" class="min-w-0 sm:col-span-2 lg:col-span-1">
          <UInput
            v-model="filters.q"
            size="md"
            class="w-full"
            :placeholder="t('appointments.searchPlaceholder')"
            icon="i-lucide-search"
            :ui="filterControlUi"
          />
        </UFormField>
        <UFormField v-if="canPlanAllAppointments" :label="teacherLabel" class="min-w-0">
          <USelect
            v-model="teacherFilterModel"
            size="md"
            :items="teacherFilterItems"
            class="w-full"
            :ui="filterSelectUi"
          />
        </UFormField>
        <UFormField :label="t('common.lessonType')" class="min-w-0">
          <USelect
            v-model="lessonTypeFilterModel"
            size="md"
            :items="lessonTypeFilterItems"
            class="w-full"
            :ui="filterSelectUi"
          />
        </UFormField>
        <UFormField :label="t('common.status')" class="min-w-0">
          <USelect
            v-model="filters.status"
            size="md"
            :items="statusOptions"
            class="w-full"
            :ui="filterSelectUi"
          />
        </UFormField>
        <UFormField :label="t('common.from')" class="min-w-0">
          <UInput v-model="filters.from" type="date" size="md" class="w-full" :ui="filterControlUi" />
        </UFormField>
        <UFormField :label="t('common.to')" class="min-w-0">
          <UInput v-model="filters.to" type="date" size="md" class="w-full" :ui="filterControlUi" />
        </UFormField>
      </div>
      <template #footer>
        <div class="flex flex-wrap items-center justify-between gap-3">
          <p class="inline-flex items-center gap-1.5 text-xs text-neutral-500 dark:text-neutral-400">
            <UIcon name="i-lucide-timer" class="size-3.5 shrink-0 opacity-80" />
            {{ t("common.autoApply") }}
          </p>
          <div class="flex items-center gap-2">
            <UButton size="sm" variant="ghost" color="neutral" @click="resetFilters">
              {{ t("common.reset") }}
            </UButton>
            <UButton
              size="sm"
              variant="soft"
              color="primary"
              :disabled="!canLoad"
              :loading="loading"
              @click="applyFilters"
            >
              {{ t("common.loadNow") }}
            </UButton>
          </div>
        </div>
      </template>
    </UCard>

    <div class="flex items-center justify-between gap-3 text-sm text-neutral-600 dark:text-neutral-400">
      <span>{{ rangeLabel }}</span>
      <div class="flex items-center gap-2">
        <span>{{ t("common.perPage") }}</span>
        <select
          v-model.number="pageSize"
          class="rounded-md border border-neutral-300 dark:border-neutral-700 bg-white dark:bg-neutral-900 px-2 py-1 text-sm"
        >
          <option :value="10">10</option>
          <option :value="25">25</option>
          <option :value="50">50</option>
          <option :value="100">100</option>
        </select>
      </div>
    </div>

    <div v-if="!primaryTenant" class="rounded-lg border border-neutral-200 dark:border-neutral-800 p-4 text-sm text-neutral-600 dark:text-neutral-400">
      {{ t("archive.membershipRequired") }}
    </div>
    <div v-else-if="!appointments.length && !loading" class="rounded-lg border border-neutral-200 dark:border-neutral-800 p-4 text-sm text-neutral-600 dark:text-neutral-400">
      {{ t("archive.empty") }}
    </div>
    <div v-else class="space-y-3">
      <UCard v-for="appointment in appointments" :key="appointment.id">
        <div class="flex items-start justify-between gap-3">
          <button
            type="button"
            class="min-w-0 grow cursor-pointer text-left"
            :aria-label="t('appointment.info.open')"
            @click="openAppointmentInfo(appointment)"
          >
            <div class="flex items-start gap-2">
              <div class="min-w-0">
                <p class="font-medium">{{ appointmentTitle(appointment) }}</p>
                <p class="text-sm text-neutral-600 dark:text-neutral-400">
                  {{ formatDateTime(appointment.startsAt) }}–{{ formatDateTime(appointment.endsAt).split(', ').pop() }}
                </p>
                <p v-if="appointment.teacher" class="mt-1 text-xs text-neutral-500">
                  {{ teacherLabel }}: {{ appointment.teacher.displayName }}
                </p>
              </div>
              <UBadge
                v-if="appointmentStatusLabel(appointment.status)"
                :color="appointmentStatusColor(appointment.status)"
                variant="subtle"
                class="shrink-0"
              >
                {{ appointmentStatusLabel(appointment.status) }}
              </UBadge>
            </div>
          </button>
          <div class="flex items-center gap-2">
            <UButton
              v-if="canAccessWorkspace"
              size="sm"
              color="primary"
              variant="soft"
              icon="i-lucide-rotate-ccw"
              :loading="savingId === appointment.id"
              @click="reactivateAppointment(appointment)"
            >
              {{ t("archive.reactivate") }}
            </UButton>
            <UButton
              v-if="canManageTenant"
              size="sm"
              color="error"
              variant="soft"
              icon="i-lucide-trash-2"
              :loading="savingId === appointment.id"
              @click="deleteAppointment(appointment)"
            >
              {{ t("common.delete") }}
            </UButton>
          </div>
        </div>
      </UCard>
    </div>

    <AppointmentInfoModal
      v-model:open="infoOpen"
      :appointment="infoAppointment"
      :can-edit="canAccessWorkspace"
      @edit="editFromInfo"
    />

    <UModal v-model:open="quickOpen" :ui="quickCaptureModalUi">
      <template #header>
        <div class="flex w-full items-center justify-between gap-3">
          <h2 class="min-w-0 truncate font-medium">{{ $t("home.editAppointment") }}</h2>
          <UButton size="md" variant="ghost" color="neutral" icon="i-lucide-x" @click="closeQuickCapture" />
        </div>
      </template>
      <template #body>
        <QuickCaptureForm
          v-if="editingAppointment"
          :key="editingAppointment.id"
          :appointment="editingAppointment"
          @saved="onAppointmentSaved"
          @cancel="closeQuickCapture"
        />
      </template>
    </UModal>

    <div
      v-if="pagination.totalPages > 1"
      class="flex items-center justify-between gap-3 pt-2"
    >
      <UButton
        size="sm"
        variant="outline"
        color="neutral"
        icon="i-lucide-chevron-left"
        :disabled="pagination.page <= 1 || loading"
        @click="goToPage(pagination.page - 1)"
      >
        {{ t("common.back") }}
      </UButton>
      <span class="text-sm text-neutral-600 dark:text-neutral-400">
        {{ t("common.pageOf", { page: pagination.page, total: pagination.totalPages }) }}
      </span>
      <UButton
        size="sm"
        variant="outline"
        color="neutral"
        trailing-icon="i-lucide-chevron-right"
        :disabled="pagination.page >= pagination.totalPages || loading"
        @click="goToPage(pagination.page + 1)"
      >
        {{ t("common.next") }}
      </UButton>
    </div>
  </UContainer>
  </div>
</template>
