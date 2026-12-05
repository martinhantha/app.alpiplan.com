import { onBeforeUnmount, onMounted, ref } from "vue";

/**
 * True once the window has scrolled past `compactAt`, false again only below `expandAt`.
 * Used for sticky page headers that shrink on scroll: the gap between the two thresholds is
 * larger than the height the header loses, so it cannot flicker at the edge.
 */
export function useCompactOnScroll(compactAt = 64, expandAt = 8) {
  const compact = ref(false);

  function update() {
    const y = window.scrollY;
    if (!compact.value && y > compactAt) compact.value = true;
    else if (compact.value && y < expandAt) compact.value = false;
  }

  onMounted(() => {
    window.addEventListener("scroll", update, { passive: true });
    update();
  });
  onBeforeUnmount(() => window.removeEventListener("scroll", update));

  return compact;
}
