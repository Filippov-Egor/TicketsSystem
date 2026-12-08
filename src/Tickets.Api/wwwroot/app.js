const state={token:localStorage.getItem('token'),user:JSON.parse(localStorage.getItem('user')||'null')};
const $=s=>document.querySelector(s);const $$=s=>document.querySelectorAll(s);
function authHeaders(){return state.token?{Authorization:`Bearer ${state.token}`}:{}}
async function api(url,options={}){const res=await fetch(url,{...options,headers:{'Content-Type':'application/json',...authHeaders(),...(options.headers||{})}});if(!res.ok){let e={};try{e=await res.json()}catch{}throw new Error(e.detail||e.message||e.title||`Ошибка ${res.status}`)}return res.status===204?null:res.json()}
function toast(text){const el=$('#toast');el.textContent=text;el.classList.add('show');setTimeout(()=>el.classList.remove('show'),2600)}
function updateNav(){const logged=!!state.token;$('#authBtn').hidden=logged;$('#logoutBtn').hidden=!logged;$('#ordersBtn').hidden=!logged;$('#organizerBtn').hidden=!logged||!['organizer','admin'].includes(state.user?.role)}
function money(v){return new Intl.NumberFormat('ru-RU',{style:'currency',currency:'RUB',maximumFractionDigits:0}).format(v)}
function date(v){return new Intl.DateTimeFormat('ru-RU',{day:'numeric',month:'long',hour:'2-digit',minute:'2-digit'}).format(new Date(v))}
let page = 1;
let requestId = 0;
const pageSize = 9;
async function loadEvents() {
    const request = ++requestId;
    const grid = $('#events');
    const params = new URLSearchParams({ page, pageSize, sort: $('#sort').value });
    for (const field of ['search', 'city']) {
        const value = $('#' + field).value.trim();
        if (value) params.set(field, value);
    }
    grid.setAttribute('aria-busy', 'true');
    $('#previousPage').disabled = $('#nextPage').disabled = true;
    try {
        const data = await api('/api/events?' + params);
        if (request !== requestId) return;
        if (!data.items.length && page > 1) {
            page = 1;
            return loadEvents();
        }
        grid.innerHTML = data.items.map(event => `
            <article class="listing">
                <div class="poster"><span>${date(event.startDatetime)}</span><span>${esc(event.ageRating || '0+')}</span><i aria-hidden="true">✦</i></div>
                <div class="listing-content">
                    <p class="listing-location">${esc(event.city)} · ${esc(event.venueName)}</p>
                    <h3>${esc(event.title)}</h3>
                    <p class="listing-description">${esc(event.description || '')}</p>
                    <div class="listing-footer">
                        <div><strong>${event.minPrice == null ? 'Нет билетов' : 'от ' + money(event.minPrice)}</strong><small>Доступно мест: ${event.availableTickets}</small></div>
                        <button class="button listing-open" data-id="${event.eventId}">Открыть</button>
                    </div>
                </div>
            </article>`).join('') || '<div class="empty">Событий по этому запросу нет. Попробуйте изменить название или город.</div>';
        $('#resultCount').textContent = data.total
            ? `Страница ${page} из ${Math.ceil(data.total / pageSize)} · всего ${data.total}`
            : 'Событий: 0';
        $('#previousPage').disabled = page === 1;
        $('#nextPage').disabled = page * pageSize >= data.total;
    } catch (error) {
        if (request !== requestId) return;
        grid.innerHTML = `<div class="empty" role="alert">${esc(error.message)}</div>`;
        $('#resultCount').textContent = '';
    } finally {
        if (request === requestId) grid.removeAttribute('aria-busy');
    }
}
async function openEvent(id){try{const d=await api('/api/events/'+id);const e=d.item;$('#eventDetails').innerHTML=`<div class="event-head"><p class="eyebrow">${esc(e.city)} · ${date(e.start_datetime)}</p><h2>${esc(e.title)}</h2><p>${esc(e.description||'Описание появится позже.')}</p><p class="meta">${esc(e.venue_name)}, ${esc(e.address)} · организатор ${esc(e.company_name)}</p></div><h3>Выберите места</h3><div class="ticket-list">${d.tickets.length?d.tickets.map(t=>`<label class="ticket"><input type="checkbox" name="ticket" value="${t.ticketId}" data-price="${t.price}"><span><b>${esc(t.sectionName)}</b><br><small>${t.rowNumber?'ряд '+esc(t.rowNumber)+', ':''}место ${esc(t.seatNumber||'свободное')}</small><br>${money(t.price)}</span></label>`).join(''):'<p>Свободных билетов нет.</p>'}</div><div class="purchase"><b id="sum">Итого: ${money(0)}</b><button class="button" id="buyBtn" ${d.tickets.length?'':'disabled'}>Купить</button></div>`;$('#eventDialog').showModal();$$('input[name=ticket]').forEach(x=>x.onchange=()=>{$('#sum').textContent='Итого: '+money([...$$('input[name=ticket]:checked')].reduce((s,x)=>s+Number(x.dataset.price),0))});$('#buyBtn').onclick=buy}catch(e){toast(e.message)}}
async function buy(){if(!state.token){$('#eventDialog').close();$('#authDialog').showModal();return}const ticketIds=[...$$('input[name=ticket]:checked')].map(x=>Number(x.value));if(!ticketIds.length)return toast('Выберите хотя бы один билет');try{const order=await api('/api/orders',{method:'POST',body:JSON.stringify({ticketIds})});const tx='demo-'+crypto.randomUUID();await api(`/api/orders/${order.orderId}/pay`,{method:'POST',body:JSON.stringify({paymentSystem:'demo',transactionId:tx})});$('#eventDialog').close();toast('Оплата прошла, билеты в ваших заказах');loadEvents()}catch(e){toast(e.message)}}