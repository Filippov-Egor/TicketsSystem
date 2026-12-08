const state={token:localStorage.getItem('token'),user:JSON.parse(localStorage.getItem('user')||'null')};
const $=s=>document.querySelector(s);const $$=s=>document.querySelectorAll(s);
function authHeaders(){return state.token?{Authorization:`Bearer ${state.token}`}:{}}
async function api(url,options={}){const res=await fetch(url,{...options,headers:{'Content-Type':'application/json',...authHeaders(),...(options.headers||{})}});if(!res.ok){let e={};try{e=await res.json()}catch{}throw new Error(e.detail||e.message||e.title||`Ошибка ${res.status}`)}return res.status===204?null:res.json()}
function toast(text){const el=$('#toast');el.textContent=text;el.classList.add('show');setTimeout(()=>el.classList.remove('show'),2600)}
function updateNav(){const logged=!!state.token;$('#authBtn').hidden=logged;$('#logoutBtn').hidden=!logged;$('#ordersBtn').hidden=!logged;$('#organizerBtn').hidden=!logged||!['organizer','admin'].includes(state.user?.role)}
function money(v){return new Intl.NumberFormat('ru-RU',{style:'currency',currency:'RUB',maximumFractionDigits:0}).format(v)}
function date(v){return new Intl.DateTimeFormat('ru-RU',{day:'numeric',month:'long',hour:'2-digit',minute:'2-digit'}).format(new Date(v))}

