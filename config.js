// إعدادات الاتصال حسب نطاق الموقع.
// المعاينات والنطاقات غير المعروفة تستخدم Staging حتى لا تكتب في قاعدة الإنتاج.
const productionHosts = new Set(["pager-order.vercel.app", "restaurant-order-pager.vercel.app"]);
const isProduction = productionHosts.has(window.location.hostname);

window.CFG = isProduction
  ? {
      isProduction: true,
      url: "https://vssbdzwvztgvwlxbsjym.supabase.co",
      key: "sb_publishable_4FxSwFKY44yRKerqxacjpQ_VwoOXLWD"
    }
  : {
      isProduction: false,
      url: "https://kzgwggoiymsuyypgpbcf.supabase.co",
      key: "ssb_publishable_JQGX-hL0d6G42Ya0hfxeGw_PuPqUb_A"
    };
