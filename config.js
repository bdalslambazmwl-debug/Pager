// Pager environment routing.
// The canonical Production domain uses Production Supabase.
// All Vercel preview hosts and local development remain on Staging.
// Never place a Supabase secret/service-role key in this browser file.
const PAGER_PRODUCTION_HOSTS = new Set([
  "restaurant-order-pager.vercel.app"
]);
const PAGER_ENV = PAGER_PRODUCTION_HOSTS.has(window.location.hostname)
  ? {
      name: "production",
      url: "https://vssbdzwvztgvwlxbsjym.supabase.co",
      key: "sb_publishable_4FxSwFKY44yRKerqxacjpQ_VwoOXLWD"
    }
  : {
      name: "staging",
      url: "https://kzgwggoiymsuyypgpbcf.supabase.co",
      key: "sb_publishable_JQGX-hL0d6G42Ya0hfxeGw_PuPqUb_A"
    };
window.CFG = { url: PAGER_ENV.url, key: PAGER_ENV.key, environment: PAGER_ENV.name };
