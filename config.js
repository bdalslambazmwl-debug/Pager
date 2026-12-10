// إعدادات الاتصال حسب نطاق الموقع.
// المعاينات وكل النطاقات غير المعروفة تستخدم Staging حتى لا تكتب في قاعدة الإنتاج.
// النطاق الإنتاجي المعروف فقط هو pager-order.vercel.app.
const productionHosts = new Set(["pager-order.vercel.app"]);
const isProduction = productionHosts.has(window.location.hostname);

window.CFG = isProduction
  ? {
      url: "https://vssbdzwvztgvwlxbsjym.supabase.co",
      key: "sb_publishable_4FxSwFKY44yRKerqxacjpQ_VwoOXLWD"
    }
  : {
      url: "https://kzgwggoiymsuyypgpbcf.supabase.co",
      key: "sb_publishable_JQGX-h0L0d6G42Ya0hfxeGw_PuPqUb_A"
    };
