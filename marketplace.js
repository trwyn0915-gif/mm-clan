export function initMmMarketplace(deps){
 const {supabaseClient,authenticatedRpc,getManagedAuthSession,mmSettings,activatePage,playUiClickSound,refreshUpgradeState,render,renderUpgradeShop}=deps;
 const onlineReady=()=>Boolean(deps.getOnlineReady());
 const onlineUserId=()=>deps.getOnlineUserId();
 const els={
  open:document.getElementById('mmOpenMarketplace'),back:document.getElementById('mmMarketBack'),
  add:document.getElementById('mmMarketAdd'),allTab:document.getElementById('mmMarketAllTab'),
  mineTab:document.getElementById('mmMarketMineTab'),status:document.getElementById('mmMarketStatus'),
  list:document.getElementById('mmMarketList'),overlay:document.getElementById('mmMarketFormOverlay'),
  form:document.getElementById('mmMarketForm'),formTitle:document.getElementById('mmMarketFormTitle'),
  image:document.getElementById('mmMarketImage'),chooseImage:document.getElementById('mmMarketChooseImage'),
  preview:document.getElementById('mmMarketPreview'),description:document.getElementById('mmMarketDescription'),
  channel:document.getElementById('mmMarketChannel'),group:document.getElementById('mmMarketGroup'),
  formStatus:document.getElementById('mmMarketFormStatus'),submit:document.getElementById('mmMarketSubmit'),
  cancel:document.getElementById('mmMarketCancel'),confirmOverlay:document.getElementById('mmMarketConfirmOverlay'),
  confirmTitle:document.getElementById('mmMarketConfirmTitle'),confirmMessage:document.getElementById('mmMarketConfirmMessage'),
  confirmAccept:document.getElementById('mmMarketConfirmAccept'),confirmCancel:document.getElementById('mmMarketConfirmCancel')
 };
 let tab='all',editingAd=null,busy=false,selectedFile=null,previewUrl='',pendingConfirm=null,offset=0,loadSequence=0;
 const bucket='mm-market-images';
 const t=(fa,en)=>mmSettings.language==='en'?en:fa;
 const englishDigits=value=>String(value??'').replace(/[۰-۹٠-٩]/g,d=>{const n='۰۱۲۳۴۵۶۷۸۹'.indexOf(d);return String(n>=0?n:'٠١٢٣٤٥٦٧٨٩'.indexOf(d));});
 const AVATAR_BASE='https://brunodelorence.com/experiments/character-picker/';
 const AVATAR_FILES={robot:'robot-3d-23d38062f340.webp',gift:'gift-3d-c582bec17c61.webp',heart:'heart-3d-6067f62af297.webp',star:'star-3d-3b6683298df7.webp',bubble:'bubble-3d-c0930c190908.webp',calendar:'calendar-3d-e99464209cbf.webp',bulb:'bulb-3d-d55f5fd4d1ea.webp',envelope:'envelope-3d-24b90a2a495f.webp',gear:'gear-3d-2d3e7cda2aa4.webp',folder:'folder-3d-449b82b9f073.webp',book:'book-3d-1f63dd5d23b9.webp',chart:'chart-3d-122015d97523.webp',pin:'pin-3d-ca69d6bcffe4.webp',padlock:'padlock-3d-0c76042a5ec9.webp',flame:'flame-3d-4e0b9be3b98e.webp',browser:'browser-3d-759d64556239.webp',briefcase:'briefcase-3d-38f9b8e338fd.webp',clipboard:'clipboard-3d-022a141e3fff.webp',bolt:'bolt-3d-e4c518eb54fa.webp',ball:'ball-3d-39752beba86c.webp'};
 const AVATAR_FILTERS={robot:'hue-rotate(30deg) saturate(1.42) brightness(0.98)',gift:'hue-rotate(220deg) saturate(1.42) brightness(0.98)',heart:'hue-rotate(205deg) saturate(1.42) brightness(0.98)',star:'hue-rotate(263deg) saturate(1.42) brightness(0.98)',bubble:'hue-rotate(50deg) saturate(1.42) brightness(0.98)',calendar:'hue-rotate(245deg) saturate(1.42) brightness(0.98)',bulb:'hue-rotate(283deg) saturate(1.42) brightness(0.98)',envelope:'hue-rotate(125deg) saturate(1.42) brightness(0.98)',gear:'hue-rotate(5deg) saturate(1.42) brightness(0.98)',folder:'hue-rotate(185deg) saturate(1.42) brightness(0.98)',book:'hue-rotate(80deg) saturate(1.42) brightness(0.98)',chart:'hue-rotate(257deg) saturate(1.42) brightness(0.98)',pin:'hue-rotate(120deg) saturate(1.42) brightness(0.98)',padlock:'hue-rotate(215deg) saturate(1.42) brightness(0.98)',flame:'hue-rotate(237deg) saturate(1.42) brightness(0.98)',browser:'hue-rotate(0deg) saturate(1.42) brightness(0.98)',briefcase:'hue-rotate(45deg) saturate(1.42) brightness(0.98)',clipboard:'hue-rotate(145deg) saturate(1.42) brightness(0.98)',bolt:'hue-rotate(263deg) saturate(1.42) brightness(0.98)',ball:'hue-rotate(90deg) saturate(1.42) brightness(0.98)'};
 let viewObserver=null,openAdMenu=null;
 const setStatus=(message,isError=false)=>{els.status.classList.remove('is-loading');els.status.textContent=message||'';els.status.classList.toggle('mm-market-error',Boolean(isError));};
  const setLoadingStatus=()=>{els.status.classList.remove('mm-market-error');els.status.classList.add('is-loading');els.status.replaceChildren();const spinner=document.createElement('span');spinner.className='mm-market-spinner';spinner.setAttribute('role','status');spinner.setAttribute('aria-label',t('در حال دریافت پست‌ها','Loading posts'));els.status.append(spinner);};
 const setFormStatus=(message,isError=false)=>{els.formStatus.textContent=message;els.formStatus.classList.toggle('mm-market-error',Boolean(isError));};
 async function rpc(name,args={}){const response=await authenticatedRpc(name,args);if(response?.error)throw response.error;return response?.data;}
 function publicImage(path){return path?supabaseClient.storage.from(bucket).getPublicUrl(path)?.data?.publicUrl||'':'';}
 function safeUrl(raw,allowAny=true){
  const value=String(raw||'').trim();if(!value)return '';
  const candidate=/^https?:\/\//i.test(value)?value:'https://'+value;
  try{const u=new URL(candidate);if(u.protocol!=='https:'||!u.hostname||u.username||u.password)return '';
   if(!allowAny&&!['rubika.ir','www.rubika.ir'].includes(u.hostname.toLowerCase()))return '';
   return candidate;
  }catch{return '';}
 }
 function normalizeChannel(raw){
  let value=String(raw||'').trim();if(!value)return '';value=value.replace(/^@/,'');
  value=value.replace(/^http:\/\//i,'https://');
  if(!/^https?:\/\//i.test(value)&&!/^www\./i.test(value)&&!/^rubika\.ir\//i.test(value))value='rubika.ir/'+value;
  const safe=safeUrl(value,false);if(!safe)return '';
  try{const u=new URL(safe);if(u.hostname.toLowerCase().replace(/^www\./,'')!=='rubika.ir'||/\/(joing|joinc)\//i.test(u.pathname))return '';return 'https://rubika.ir'+u.pathname;}catch{return '';}
 }
 function normalizeGroup(raw){
  const value=String(raw||'').trim();if(!value)return '';
  if(/^https?:\/\//i.test(value)||/^www\./i.test(value)||/^[A-Za-z0-9.-]+\.[A-Za-z]{2,}\//.test(value)){
   const href=safeUrl(value,true);if(!href)return '';
   try{return ['rubika.ir','www.rubika.ir'].includes(new URL(href).hostname.toLowerCase())?href:'';}catch{return '';}
  }
  return /^@?[A-Za-z0-9_.-]{2,128}$/.test(value)?value:'';
 }
 function formatDate(value){const d=new Date(value);if(!Number.isFinite(d.getTime()))return '—';return englishDigits(new Intl.DateTimeFormat(mmSettings.language==='en'?'en-US':'fa-IR',{dateStyle:'short',timeStyle:'short'}).format(d));}
 function pendingRequest(action,fingerprint){
  const key='mm_market_pending_'+String(onlineUserId()||'')+'_'+action;let saved=null;try{saved=JSON.parse(localStorage.getItem(key)||'null')}catch{}
  if(saved?.fingerprint===fingerprint&&typeof saved.id==='string')return {
   id:saved.id,imagePath:saved.imagePath||'',
   setImagePath:path=>{saved.imagePath=path;localStorage.setItem(key,JSON.stringify(saved));},
   clear:()=>localStorage.removeItem(key)
  };
  const record={id:crypto.randomUUID(),fingerprint,imagePath:''};localStorage.setItem(key,JSON.stringify(record));
  return {id:record.id,imagePath:'',setImagePath:path=>{record.imagePath=path;localStorage.setItem(key,JSON.stringify(record));},clear:()=>localStorage.removeItem(key)};
 }
 async function cleanupImages(){
  try{const paths=await rpc('mm_market_get_cleanup_paths');if(!Array.isArray(paths))return;
   for(const path of paths){if(typeof path!=='string'||!path)continue;
    const {error}=await supabaseClient.storage.from(bucket).remove([path]);
    if(!error)await rpc('mm_market_ack_cleanup_path',{p_object_path:path});
   }
  }catch(error){console.warn('Marketplace image cleanup will retry later',error);}
 }
 function setPreview(url){if(previewUrl){URL.revokeObjectURL(previewUrl);previewUrl='';}if(url){if(String(url).startsWith('blob:'))previewUrl=url;els.preview.src=url;els.preview.hidden=false;}else{els.preview.removeAttribute('src');els.preview.hidden=true;}}
 function openForm(ad=null){
  if(!onlineReady()||busy)return;editingAd=ad;selectedFile=null;els.form.reset();els.image.value='';setPreview('');
  els.formTitle.textContent=ad?t('ویرایش پست','Edit post'):t('افزودن پست','Create a post');
  els.description.value=ad?.description||'';els.channel.value=ad?.channel_url||'';els.group.value=ad?.group_url||'';
  if(ad?.image_path)setPreview(publicImage(ad.image_path));
  els.submit.textContent=ad?t('پرداخت ۵ میلیون و ذخیره','Pay 5M and save'):t('پرداخت ۴۰ میلیون و انتشار','Pay 40M and publish');
  setFormStatus(ad?t('هزینه ویرایش: ۵٬۰۰۰٬۰۰۰ سکه. زمان انقضا و جایگاه تغییر نمی‌کند.','Editing fee: 5,000,000 coins. Expiry and position stay unchanged.'):t('هزینه انتشار: ۴۰٬۰۰۰٬۰۰۰ سکه','Publishing fee: 40,000,000 coins'));
  els.overlay.classList.add('is-open');els.overlay.setAttribute('aria-hidden','false');
 }
 function closeForm(){els.overlay.classList.remove('is-open');els.overlay.setAttribute('aria-hidden','true');els.form.reset();selectedFile=null;editingAd=null;setPreview('');}
 function buildLink(label,url){if(!url)return null;const href=safeUrl(url,true);if(!href)return null;const a=document.createElement('a');a.className='mm-market-link';a.href=href;a.target='_blank';a.rel='noopener noreferrer';a.textContent=label;return a;}
 function buildGroupAction(value){
  if(!value)return null;
  const isLink=/^https?:\/\//i.test(value)||/^www\./i.test(value)||value.includes('/');
  const href=isLink?safeUrl(value,true):'';
  if(href){
   try{if(['rubika.ir','www.rubika.ir'].includes(new URL(href).hostname.toLowerCase()))return buildLink(t('ورود به گپ','Open group'),href);}catch{}
   return null;
  }
  const button=document.createElement('button');button.type='button';button.className='mm-market-link';button.textContent=t('کپی آیدی گپ','Copy group ID');
  button.addEventListener('click',async()=>{try{await navigator.clipboard.writeText(value);button.textContent=t('آیدی کپی شد ✓','ID copied ✓');}catch{setStatus(t('کپی آیدی ممکن نشد.','Could not copy the ID.'),true);}});
  return button;
 }
 async function copyMarketShareLink(value){
  if(navigator.clipboard?.writeText){await navigator.clipboard.writeText(value);return;}
  const field=document.createElement('textarea');field.value=value;field.setAttribute('readonly','');field.style.position='fixed';field.style.opacity='0';document.body.append(field);field.select();
  const copied=document.execCommand('copy');field.remove();if(!copied)throw new Error('market_share_copy_failed');
 }
 async function sharePost(ad){
  const url=new URL(window.location.href);url.searchParams.set('market_post',String(ad.id));
  const shareUrl=url.toString();
  const payload={title:'POST MARKET',text:t('مشاهده پست '+(ad.player_id||'')+' در بازار MM','View '+(ad.player_id||'')+' post on MM POST MARKET'),url:shareUrl};
  try{
   if(typeof navigator.share==='function'){await navigator.share(payload);return;}
   await copyMarketShareLink(shareUrl);setStatus(t('لینک پست کپی شد.','Post link copied.'));
  }catch(error){
   if(error?.name==='AbortError')return;
   try{await copyMarketShareLink(shareUrl);setStatus(t('لینک پست کپی شد.','Post link copied.'));}
   catch(copyError){console.warn('Marketplace share failed',error,copyError);setStatus(t('اشتراک‌گذاری یا کپی لینک ممکن نشد.','Sharing or copying the link failed.'),true);}
  }
 }
 function closeAdMenu(){if(openAdMenu){openAdMenu.remove();openAdMenu=null;}document.removeEventListener('pointerdown',onMenuOutside,true);document.removeEventListener('keydown',onMenuKey,true);}
 function onMenuOutside(e){if(openAdMenu&&!openAdMenu.contains(e.target)&&!e.target.closest?.('.mm-market-owner-menu-button'))closeAdMenu();}
 function onMenuKey(e){if(e.key==='Escape')closeAdMenu();}
 function formatMarketCoins(value){
  const n=Math.max(0,Number(value)||0);
  if(n>=1000000)return englishDigits((n/1000000).toFixed(1).replace(/\.0$/,'')+'M');
  if(n>=1000)return englishDigits((n/1000).toFixed(1).replace(/\.0$/,'')+'K');
  return englishDigits(Math.floor(n).toLocaleString('en-US'));
 }
 function updateIncomeBadge(wrap,ad){
  let node=wrap.querySelector('.mm-market-income-badge');
  const total=Math.max(0,Number(ad.income_total)||0);
  if(!ad.is_mine&&total<=0){node?.remove();return;}
  if(!node){node=document.createElement('span');node.className='mm-market-income-badge';wrap.append(node);}
  node.textContent=t('درآمد پست: '+formatMarketCoins(total)+' سکه','Post income: '+formatMarketCoins(total)+' coins');
 }
 async function claimPostIncome(ad){
  if(busy||!onlineReady())return;
  const req=pendingRequest('post_income_'+ad.id,String(ad.id));
  busy=true;
  try{
   const result=await rpc('mm_market_claim_post_income',{p_ad_id:Number(ad.id),p_request_id:req.id});
   if(!result?.success||Number(result.amount)<=0)throw new Error('market_post_income_empty');
   req.clear();
   ad.income_total=Number(result.income_total??ad.income_total??0);
   ad.income_claimable=Number(result.income_claimable??0);
   let refreshFailed=false;
   try{await refreshUpgradeState();render();renderUpgradeShop();}
   catch(refreshError){console.warn('Marketplace income wallet refresh failed after successful claim',refreshError);refreshFailed=true;}
   await load(tab);
   if(refreshFailed)setStatus(t('واریز انجام شد؛ نمایش موجودی به‌روزرسانی نشد. بازی را تازه‌سازی کن.','Coins were credited, but the balance display did not refresh. Reload the game.'),true);
  }catch(error){console.error('Marketplace post income claim failed',error);setStatus(errorText(error),true);}
  finally{busy=false;}
 }
 function showAdMenu(button,ad){
  closeAdMenu();const menu=document.createElement('div');menu.className='mm-market-owner-menu';menu.setAttribute('role','menu');
  const item=(label,fn,danger=false,disabled=false)=>{const b=document.createElement('button');b.type='button';b.className='mm-market-owner-menu-item'+(danger?' danger':'');b.setAttribute('role','menuitem');b.textContent=label;b.disabled=disabled;b.addEventListener('click',()=>{if(b.disabled)return;closeAdMenu();fn();});menu.append(b);return b;};
  if(ad.is_mine){
   item(t('ویرایش','Edit'),()=>openForm(ad));
   item(t('بالا بردن','Promote'),()=>askConfirm('bump',ad));
   const claimable=Math.max(0,Number(ad.income_claimable)||0);
   item(claimable>0?t('دریافت درآمد پست ('+formatMarketCoins(claimable)+')','Claim post income ('+formatMarketCoins(claimable)+')'):t('درآمدی برای دریافت نیست','No income to claim'),()=>claimPostIncome(ad),false,claimable<=0);
  }
  if(ad.is_mine||ad.is_admin)item(t('حذف','Delete'),()=>askConfirm(ad.is_admin&&!ad.is_mine?'admin_delete':'delete',ad),true);
  if(!menu.childElementCount)return;document.body.append(menu);openAdMenu=menu;const r=button.getBoundingClientRect();
  menu.style.top=Math.max(8,Math.min(window.innerHeight-menu.offsetHeight-8,r.bottom+6))+'px';menu.style.right=Math.max(10,window.innerWidth-r.right)+'px';
  document.addEventListener('pointerdown',onMenuOutside,true);document.addEventListener('keydown',onMenuKey,true);
 }
 function observeAdView(card,ad){
  if(!('IntersectionObserver' in window)||card.dataset.viewObserved==='1')return;
  if(!viewObserver)viewObserver=new IntersectionObserver(entries=>{for(const entry of entries){if(!entry.isIntersecting||entry.intersectionRatio<0.25)continue;const el=entry.target;viewObserver.unobserve(el);const node=el.querySelector('.mm-market-view-count');void rpc('mm_market_record_ad_view',{p_ad_id:Number(el.dataset.marketAdId)}).then(v=>{if(node&&Number.isFinite(Number(v?.views)))node.textContent=englishDigits(Number(v.views).toLocaleString('en-US'));}).catch(e=>console.warn('Marketplace view count update failed',e));}},{root:els.list.closest('.mm-market-shell')||null,threshold:[0.25]});
  card.dataset.viewObserved='1';card.dataset.marketAdId=String(ad.id);viewObserver.observe(card);
 }
 function buildCard(ad){
  const card=document.createElement('article');card.className='mm-market-card';card.id='mm-market-post-'+String(ad.id);card.dataset.marketAdId=String(ad.id);
  const head=document.createElement('div');head.className='mm-market-card-head';
  const identity=document.createElement('div');identity.className='mm-market-identity';
  const avatar=document.createElement('img');avatar.className='mm-market-avatar';avatar.alt=t('آواتار بازیکن','Player avatar');avatar.loading='lazy';avatar.decoding='async';avatar.src=AVATAR_BASE+(AVATAR_FILES[ad.avatar_character_id]||AVATAR_FILES.robot);avatar.style.filter=AVATAR_FILTERS[ad.avatar_character_id]||AVATAR_FILTERS.robot;avatar.onerror=()=>{avatar.removeAttribute('src');avatar.hidden=true;};
  const owner=document.createElement('strong');owner.className='mm-market-owner';owner.textContent=ad.player_id||t('بازیکن','Player');identity.append(avatar,owner);
  if(ad.player_id==='MMTORFiN3'){
   const verified=document.createElement('img');verified.className='mm-owner-verified-badge';verified.src='assets/mm-verified-blue.svg';verified.alt=t('مالک تأییدشده','Verified owner');verified.title=t('مالک تأییدشده','Verified owner');identity.append(verified);
  }
  head.append(identity);
  if(ad.is_mine||ad.is_admin){const mb=document.createElement('button');mb.type='button';mb.className='mm-market-owner-menu-button';mb.innerHTML='<span aria-hidden="true">⋮</span>'; mb.setAttribute('aria-label',t('مدیریت پست','Manage post'));mb.setAttribute('aria-haspopup','menu');mb.addEventListener('click',e=>{e.stopPropagation();if(openAdMenu){closeAdMenu();return;}showAdMenu(mb,ad);});head.append(mb);}
  card.append(head);
  const wrap=document.createElement('div');wrap.className='mm-market-image-wrap';const img=document.createElement('img');img.className='mm-market-image';img.loading='lazy';img.alt=t('تصویر پست','Post image');img.src=publicImage(ad.image_path);wrap.append(img);
  const badge=document.createElement('span');badge.className='mm-market-view-badge';badge.innerHTML='<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M2 12s3.6-7 10-7 10 7 10 7-3.6 7-10 7S2 12 2 12Z" fill="none" stroke="currentColor" stroke-width="2"/><circle cx="12" cy="12" r="3" fill="currentColor"/></svg>';
  const count=document.createElement('span');count.className='mm-market-view-count';count.textContent=englishDigits(Number(ad.views||0).toLocaleString('en-US'));badge.append(count);wrap.append(badge);
  updateIncomeBadge(wrap,ad);
  const share=document.createElement('button');share.type='button';share.className='mm-market-share-button';share.setAttribute('aria-label',t('اشتراک‌گذاری پست','Share post'));share.title=t('اشتراک‌گذاری','Share');
  share.innerHTML='<svg viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="18" cy="5" r="3"/><circle cx="6" cy="12" r="3"/><circle cx="18" cy="19" r="3"/><path d="m8.59 13.51 6.83 3.98m-.01-10.98-6.82 3.98"/></svg>';
  share.addEventListener('click',event=>{event.stopPropagation();void sharePost(ad);});wrap.append(share);
  const votes=document.createElement('div');votes.className='mm-market-image-votes';votes.setAttribute('aria-label',t('پسندیدن پست','Like post'));
  const like=document.createElement('button');like.type='button';like.className='mm-market-image-vote like'+(Number(ad.my_vote)===1?' active':'');like.setAttribute('aria-label',t('پسندیدن پست','Like post'));like.innerHTML='<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M14.5998 8.00033H21C22.1046 8.00033 23 8.89576 23 10.0003V12.1047C23 12.3659 22.9488 12.6246 22.8494 12.8662L19.755 20.3811C19.6007 20.7558 19.2355 21.0003 18.8303 21.0003H2C1.44772 21.0003 1 20.5526 1 20.0003V10.0003C1 9.44804 1.44772 9.00033 2 9.00033H5.48184C5.80677 9.00033 6.11143 8.84246 6.29881 8.57701L11.7522 0.851355C11.8947 0.649486 12.1633 0.581978 12.3843 0.692483L14.1984 1.59951C15.25 2.12534 15.7931 3.31292 15.5031 4.45235L14.5998 8.00033ZM7 10.5878V19.0003H18.1606L21 12.1047V10.0003H14.5998C13.2951 10.0003 12.3398 8.77128 12.6616 7.50691L13.5649 3.95894C13.6229 3.73105 13.5143 3.49353 13.3039 3.38837L12.6428 3.0578L7.93275 9.73038C7.68285 10.0844 7.36341 10.3746 7 10.5878ZM5 11.0003H3V19.0003H5V11.0003Z"/></svg>';
  const likeCount=document.createElement('span');likeCount.textContent=englishDigits(Number(ad.likes||0).toLocaleString('en-US'));like.append(likeCount);
  const vote=async()=>{if(busy||like.disabled)return;like.disabled=true;try{const req=pendingRequest('vote_'+ad.id,'1');const result=await rpc('mm_market_vote_ad',{p_ad_id:Number(ad.id),p_vote:1,p_request_id:req.id});const nextVote=Number(result?.my_vote);if(![0,1].includes(nextVote))throw new Error('invalid_market_vote_response');req.clear();const previousVote=Number(ad.my_vote)||0;ad.likes=Math.max(0,Number(ad.likes||0)+(nextVote===1?1:0)-(previousVote===1?1:0));ad.my_vote=nextVote;if(result&&Object.prototype.hasOwnProperty.call(result,'income_total'))ad.income_total=Number(result.income_total)||0;if(result&&Object.prototype.hasOwnProperty.call(result,'income_claimable'))ad.income_claimable=Number(result.income_claimable)||0;updateIncomeBadge(wrap,ad);like.classList.toggle('active',nextVote===1);likeCount.textContent=englishDigits(Number(ad.likes).toLocaleString('en-US'));}catch(error){console.warn('Marketplace like failed',error);setStatus(t('ثبت لایک ناموفق بود. دوباره تلاش کن.','Like failed. Please try again.'),true);}finally{like.disabled=false;}};
  like.addEventListener('click',e=>{e.stopPropagation();void vote();});votes.append(like);wrap.append(votes);card.append(wrap);
  const desc=document.createElement('p');desc.className='mm-market-description';desc.textContent=ad.description||'';card.append(desc);
  const links=document.createElement('div');links.className='mm-market-links';const ch=buildLink(t('مشاهده کانال','Open channel'),ad.channel_url),gr=buildGroupAction(ad.group_url);if(ch)links.append(ch);if(gr)links.append(gr);if(links.childElementCount)card.append(links);
  observeAdView(card,ad);return card;
 }
 async function load(nextTab=tab){
  if(!onlineReady())return;
  tab=nextTab==='mine'?'mine':'all';offset=0;
  const sequence=++loadSequence;
  els.allTab.classList.toggle('active',tab==='all');els.mineTab.classList.toggle('active',tab==='mine');
  els.list.replaceChildren();await loadPage(false,true,sequence,tab);
 }
 async function loadPage(append=false,runCleanup=false,sequence=loadSequence,requestedTab=tab){
  if(!onlineReady()||sequence!==loadSequence||requestedTab!==tab)return;
  if(!append)els.list.replaceChildren();
  const oldMore=els.list.querySelector('[data-market-load-more]');if(oldMore)oldMore.remove();
  const oldRetry=els.list.querySelector('[data-market-retry]');if(oldRetry)oldRetry.remove();
  const pageOffset=offset;
  setLoadingStatus();
  try{
   if(runCleanup)await cleanupImages();
   const ads=await rpc(requestedTab==='mine'?'mm_market_get_my_ads':'mm_market_get_ads',requestedTab==='all'?{p_limit:50,p_offset:pageOffset}:{});
   if(sequence!==loadSequence||requestedTab!==tab)return;
   if(!Array.isArray(ads))throw new Error('invalid_market_response');
   if(!ads.length&&!append){setStatus('');const empty=document.createElement('div');empty.className='mm-market-empty';empty.textContent=requestedTab==='mine'?t('هنوز پست ثبت نکرده‌ای. با دکمه + اولین پست خودت را منتشر کن.','You have not posted an ad yet. Use + to create one.'):t('هنوز پست فعالی وجود ندارد. اولین پست را منتشر کن.','No active ads yet. Be the first to post.');els.list.append(empty);return;}
   setStatus('');
   for(const ad of ads)els.list.append(buildCard(ad));
   const sharedPostId=new URLSearchParams(window.location.search).get('market_post');
   if(requestedTab==='all'&&sharedPostId&&/^\d+$/.test(sharedPostId)){
    const sharedCard=els.list.querySelector('[data-market-ad-id="'+sharedPostId+'"]');
    if(sharedCard)requestAnimationFrame(()=>sharedCard.scrollIntoView({behavior:'smooth',block:'center'}));
   }
   if(requestedTab==='all'&&ads.length===50&&pageOffset<950){
    offset=pageOffset+ads.length;
    const more=document.createElement('button');more.type='button';more.className='mm-market-action primary';more.dataset.marketLoadMore='1';more.textContent=t('نمایش پست‌های بیشتر','Load more posts');more.addEventListener('click',()=>loadPage(true,false,sequence,requestedTab));els.list.append(more);
   }
  }catch(error){
   if(sequence!==loadSequence||requestedTab!==tab)return;
   console.error('Marketplace load failed',error);setStatus(t('دریافت پست‌ها ناموفق بود. اتصال را بررسی کن.','Could not load posts. Check your connection.'),true);
   const retry=document.createElement('button');retry.type='button';retry.className='mm-market-action primary';retry.dataset.marketRetry='1';retry.textContent=t('تلاش مجدد','Retry');
   retry.addEventListener('click',()=>append?loadPage(true,runCleanup,sequence,requestedTab):load(requestedTab));els.list.append(retry);
  }
 }
 async function uploadImage(file){
  if(!file)throw new Error('market_image_required');
  const types={'image/jpeg':'jpg','image/png':'png','image/webp':'webp','image/gif':'gif'};
  if(!types[file.type]||file.size<=0||file.size>5242880)throw new Error('market_image_invalid');
  const userId=String(onlineUserId()||'');
  if(!userId)throw new Error('Authenticated game session unavailable.');
  const upload=async token=>{
   const form=new FormData();
   form.append('access_token',token);
   form.append('image',file,file.name||('market-image.'+types[file.type]));
   const url='https://nnvcwtwmmhmaivkmunkv.supabase.co/functions/v1/mm-market-image-upload?apikey='+encodeURIComponent('sb_publishable_D-OsVMVlwlmNIo4aNkyyAA_XEGhJ9mP');
   return fetch(url,{method:'POST',mode:'cors',credentials:'omit',body:form});
  };
  let session=await getManagedAuthSession();
  if(!session?.access_token||session.user?.id!==userId)throw new Error('Game account changed; reload to protect account data.');
  let response=await upload(session.access_token);
  if(response.status===401){
   const refreshed=await authenticatedRpc('mm_get_server_time');
   if(refreshed?.error)throw refreshed.error;
   session=await getManagedAuthSession();
   if(!session?.access_token||session.user?.id!==userId)throw new Error('Game account changed during upload; reload to protect account data.');
   response=await upload(session.access_token);
  }
  const bodyText=await response.text();
  let payload=null;
  if(bodyText){try{payload=JSON.parse(bodyText)}catch{payload={message:bodyText}}}
  if(!response.ok){
   const error=new Error(payload?.error||payload?.message||('Image upload failed ('+response.status+').'));
   error.status=response.status;error.code=payload?.error||payload?.code||String(response.status);throw error;
  }
  const path=payload?.path;
  if(typeof path!=='string'||!path.startsWith(userId+'/')||!new RegExp('^'+userId.replace(/[.*+?^${}()|[\]\\]/g,'\\  const path=userId+'/'+crypto.randomUUID()+'.'+types[file.type];
  const upload=async token=>fetch('https://nnvcwtwmmhmaivkmunkv.supabase.co/storage/v1/object/'+bucket+'/'+path.split('/').map(encodeURIComponent).join('/'),{
   method:'POST',
   headers:{apikey:'sb_publishable_D-OsVMVlwlmNIo4aNkyyAA_XEGhJ9mP',Authorization:'Bearer '+token,'Content-Type':file.type},
   body:file
  });
  let session=await getManagedAuthSession();
  if(!session?.access_token||session.user?.id!==userId)throw new Error('Game account changed; reload to protect account data.');
  let response=await upload(session.access_token);
  if(response.status===401){
   const refreshed=await authenticatedRpc('mm_get_server_time');
   if(refreshed?.error)throw refreshed.error;
   session=await getManagedAuthSession();
   if(!session?.access_token||session.user?.id!==userId)throw new Error('Game account changed during upload; reload to protect account data.');
   response=await upload(session.access_token);
  }
  const bodyText=await response.text();
  let payload=null;
  if(bodyText){try{payload=JSON.parse(bodyText)}catch{payload={message:bodyText}}}
  if(!response.ok){
   const error=new Error(payload?.message||payload?.error||('Storage upload failed ('+response.status+').'));
   error.status=response.status;error.code=payload?.error||payload?.code||String(response.status);throw error;
  }
  return path;')+'/[0-9a-f-]{36}\\.(jpg|png|webp|gif)
 }
 function errorText(error){
  const m=String(error?.message||error||'');
  if(m.includes('insufficient_coins'))return t('موجودی سکه برای این عملیات کافی نیست.','Not enough coins for this action.');
  if(m.includes('invalid_market_channel_url'))return t('لینک کانال روبیکا معتبر نیست.','Invalid Rubika channel link.');
  if(m.includes('invalid_market_group_url'))return t('آیدی یا لینک گپ معتبر نیست.','Invalid group ID or link.');
  if(m.includes('market_idempotency_storage_unavailable'))return t('ذخیره امن درخواست ممکن نشد؛ فضای ذخیره‌سازی مرورگر را بررسی کن و دوباره تلاش کن.','Could not save the secure request token. Check browser storage and retry.');
  if(m.includes('invalid_market_image'))return t('تصویر معتبر نیست؛ دوباره انتخاب کن.','Invalid image; choose another.');
  if(m.includes('market_upload_too_large'))return t('حجم تصویر بیش از ۵ مگابایت است.','Image exceeds the 5 MB limit.');
  if(m.includes('market_upload_invalid_image'))return t('محتوای تصویر معتبر نیست؛ دوباره انتخاب کن.','The image content is invalid; choose another.');
  if(m.includes('market_upload_session_invalid'))return t('نشست حساب معتبر نیست؛ بازی را تازه‌سازی کن.','The account session is invalid; refresh the game.');
  if(m.includes('market_upload_storage_failed'))return t('ذخیره تصویر در سرور انجام نشد؛ دوباره تلاش کن.','The server could not store the image; try again.');
  if(m.includes('market_upload_origin_denied')||m.includes('market_upload_api_key_invalid'))return t('درخواست بارگذاری از مبدأ معتبر ارسال نشد.','The upload request did not come from an authorized origin.');
  if(m.includes('market_upload_invalid_response'))return t('پاسخ سرور بارگذاری تصویر معتبر نبود.','The image upload server returned an invalid response.');
  if(m.includes('market_ad_restore_expired'))return t('مهلت بازگردانی این پست تمام شده است.','The post restoration period has ended.');
  if(m.includes('market_ad_not_found'))return t('پست پیدا نشد یا دیگر در دسترس نیست.','Post not found or no longer available.');
  if(m.includes('market_post_income_pending'))return t('ابتدا درآمد این پست را دریافت کن؛ سپس می‌توانی آن را حذف کنی.','Claim this post income before deleting it.');
  if(m.includes('market_post_income_empty'))return t('درآمد قابل دریافتی برای این پست وجود ندارد.','There is no post income available to claim.');
  if(m.includes('invalid_market_description'))return t('توضیحات پست را وارد کن؛ حداکثر ۱۵۰۰ نویسه.','Enter a post description (max 1,500 characters).');
  if(error instanceof TypeError||m==='Failed to fetch'||m.toLowerCase().includes('networkerror'))return t('ارتباط با سرور بارگذاری تصویر برقرار نشد؛ اتصال یا محدودیت مرورگر را بررسی کن.','Could not connect to the image upload server. Check the connection or browser restrictions.');
  if(Number(error?.status)===401||Number(error?.status)===403)return t('نشست حساب برای بارگذاری تصویر معتبر نیست؛ بازی را تازه‌سازی و دوباره وارد شو.','The account session is not authorized to upload this image. Refresh the game and sign in again.');
  if(Number(error?.status)===413)return t('حجم تصویر بیش از حد مجاز است.','The image is larger than the allowed limit.');
  if(Number(error?.status)>=500)return t('سرور بارگذاری تصویر موقتاً پاسخ‌گو نیست؛ کمی بعد دوباره تلاش کن.','The image upload server is temporarily unavailable. Try again shortly.');
  return t('عملیات انجام نشد. دوباره تلاش کن.','The operation failed. Please try again.');
 }
 document.addEventListener('click',event=>{if(event.target?.closest?.('#mmMarketplacePage button,#mmMarketplacePage a,#mmMarketFormOverlay button,#mmMarketFormOverlay a,#mmMarketConfirmOverlay button,#mmMarketConfirmOverlay a,.mm-market-owner-menu button'))playUiClickSound();},true);
 els.open?.addEventListener('click',()=>{playUiClickSound();activatePage('marketplace');});
 els.back?.addEventListener('click',event=>{event.preventDefault();event.stopPropagation();activatePage('clicker');document.getElementById('mmLeaderboardPage')?.classList.remove('page-active');document.getElementById('mmMarketplacePage')?.classList.remove('page-active');document.getElementById('mmClickerPage')?.classList.add('page-active');document.querySelector('.mm-nav-item[data-page="leaderboard"]')?.classList.remove('active');document.querySelector('.mm-nav-item[data-page="clicker"]')?.classList.add('active');});
 els.add?.addEventListener('click',()=>openForm());
 els.allTab?.addEventListener('click',()=>load('all'));els.mineTab?.addEventListener('click',()=>load('mine'));
 els.chooseImage?.addEventListener('click',()=>els.image.click());
 els.image?.addEventListener('change',()=>{
  const f=els.image.files?.[0]||null;selectedFile=f;if(!f)return;
  if(f.size>5242880||!['image/jpeg','image/png','image/webp','image/gif'].includes(f.type)){selectedFile=null;els.image.value='';setPreview('');setFormStatus(t('فرمت تصویر باید JPG، PNG، WEBP یا GIF و حداکثر ۵ مگابایت باشد.','Image must be JPG, PNG, WEBP or GIF and at most 5 MB.'),true);return;}
  setPreview(URL.createObjectURL(f));
 });
 els.cancel?.addEventListener('click',closeForm);
 els.overlay?.addEventListener('click',e=>{if(e.target===els.overlay&&!busy)closeForm();});
 els.form?.addEventListener('submit',async e=>{
  e.preventDefault();if(busy||!onlineReady())return;
  const description=els.description.value.trim(),channelRaw=els.channel.value.trim(),groupRaw=els.group.value.trim();
  if(!description){setFormStatus(t('توضیحات پست را وارد کن.','Enter a post description.'),true);return;}
  if(description.length>1500){setFormStatus(t('توضیحات حداکثر ۱۵۰۰ نویسه است.','Description is limited to 1,500 characters.'),true);return;}
  const channelUrl=normalizeChannel(channelRaw),groupUrl=normalizeGroup(groupRaw);
  if(channelRaw&&!channelUrl){setFormStatus(t('لینک کانال روبیکا معتبر نیست. شناسه یا لینک کانال را بررسی کن.','Invalid Rubika channel. Check the link or username.'),true);return;}
  if(groupRaw&&!groupUrl){setFormStatus(t('آیدی گپ یا لینک HTTPS معتبر وارد کن.','Enter a valid group ID or HTTPS link.'),true);return;}
  if(!editingAd&&!selectedFile){setFormStatus(t('انتخاب تصویر پست ضروری است.','A post image is required.'),true);return;}
  const wasEditing=Boolean(editingAd);busy=true;els.submit.disabled=true;els.cancel.disabled=true;els.chooseImage.disabled=true;els.submit.textContent=t('در حال ثبت…','Submitting…');
  let refreshFailed=false;
  try{
   let imagePath=editingAd?.image_path||'';
   if(wasEditing){
    const fileSig=selectedFile?[selectedFile.name,selectedFile.size,selectedFile.lastModified,selectedFile.type].join(':'):imagePath;
    const fingerprint=JSON.stringify(['edit',Number(editingAd.id),description,imagePath,channelUrl,groupUrl,fileSig]);
    const request=pendingRequest('edit_'+editingAd.id,fingerprint);
    imagePath=request.imagePath||imagePath;
    if(selectedFile&&!request.imagePath){imagePath=await uploadImage(selectedFile);request.setImagePath(imagePath);}
    await rpc('mm_market_update_ad',{p_ad_id:Number(editingAd.id),p_description:description,p_image_path:imagePath,p_channel_url:channelUrl||null,p_group_url:groupUrl||null,p_request_id:request.id});
    request.clear();
   }else{
    const f=selectedFile,fileSig=[f.name,f.size,f.lastModified,f.type].join(':');
    const fingerprint=JSON.stringify(['publish',description,channelUrl,groupUrl,fileSig]);
    const request=pendingRequest('publish',fingerprint);
    imagePath=request.imagePath;
    if(!imagePath){imagePath=await uploadImage(f);request.setImagePath(imagePath);}
    await rpc('mm_market_create_ad',{p_description:description,p_image_path:imagePath,p_channel_url:channelUrl||null,p_group_url:groupUrl||null,p_request_id:request.id});
    request.clear();
   }
   closeForm();await cleanupImages();
   try{await refreshUpgradeState();render();renderUpgradeShop();}
   catch(refreshError){console.warn('Marketplace wallet display refresh failed after successful charge',refreshError);refreshFailed=true;}
   busy=false;await load(tab);
   if(refreshFailed)setStatus(t('عملیات با موفقیت ثبت شد؛ نمایش موجودی به‌روزرسانی نشد. یک‌بار بازی را تازه‌سازی کن.','The operation succeeded, but the balance display did not refresh. Reload the game once.'),true);
  }catch(error){console.error('Marketplace ad submit failed',error);setFormStatus(errorText(error),true);}
  finally{busy=false;els.submit.disabled=false;els.cancel.disabled=false;els.chooseImage.disabled=false;if(els.overlay.classList.contains('is-open'))els.submit.textContent=editingAd?t('پرداخت ۵ میلیون و ذخیره','Pay 5M and save'):t('پرداخت ۴۰ میلیون و انتشار','Pay 40M and publish');}
 });
 function askConfirm(type,ad){
  pendingConfirm={type,ad};els.confirmTitle.textContent=type==='admin_delete'?t('حذف مدیریتی پست','Moderation delete'):type==='delete'?t('حذف پست','Delete post'):ad.status==='expired'?t('بازگردانی پست','Restore post'):t('بالا بردن پست','Bump post');
  const msg=type==='admin_delete'?t('این پست از بازار حذف می‌شود و دیگر برای بازیکنان نمایش داده نخواهد شد. ادامه می‌دهی؟','This post will be removed from the marketplace and no longer shown to players. Continue?'):type==='delete'?t('پست حذف می‌شود و هزینه انتشار ۴۰ میلیون سکه به شما برنمی‌گردد. ادامه می‌دهی؟','The ad will be deleted. Its 40M publishing fee will not be refunded. Continue?'):ad.status==='expired'?t('با پرداخت ۲۰ میلیون سکه، پست دوباره فعال می‌شود و ۷ روز اعتبار تازه می‌گیرد.','Pay 20M coins to reactivate the ad for a new 7-day period.'):t('با پرداخت ۲۰ میلیون سکه، پست به بالای فهرست منتقل می‌شود. تاریخ انقضا تغییر نمی‌کند.','Pay 20M coins to move the ad to the top. Expiry date will not change.');
  els.confirmMessage.textContent=englishDigits(msg);els.confirmMessage.classList.remove('mm-market-error');els.confirmOverlay.classList.add('is-open');els.confirmOverlay.setAttribute('aria-hidden','false');
 }
 function closeConfirm(){els.confirmOverlay.classList.remove('is-open');els.confirmOverlay.setAttribute('aria-hidden','true');pendingConfirm=null;}
 els.confirmCancel?.addEventListener('click',closeConfirm);
 els.confirmOverlay?.addEventListener('click',e=>{if(e.target===els.confirmOverlay)closeConfirm();});
 els.confirmAccept?.addEventListener('click',async()=>{
  const pending=pendingConfirm;if(!pending||busy)return;let refreshFailed=false;busy=true;els.confirmAccept.disabled=true;els.confirmCancel.disabled=true;els.confirmAccept.textContent=t('در حال انجام…','Processing…');
  try{
   if(pending.type==='delete'){await rpc('mm_market_delete_ad',{p_ad_id:Number(pending.ad.id)});await cleanupImages();}
   else if(pending.type==='admin_delete'){await rpc('mm_market_admin_delete_ad',{p_ad_id:Number(pending.ad.id)});await cleanupImages();}
   else{
    const req=pendingRequest('bump_'+pending.ad.id,String(pending.ad.id));
    await rpc('mm_market_bump_ad',{p_ad_id:Number(pending.ad.id),p_request_id:req.id});req.clear();
    try{await refreshUpgradeState();render();renderUpgradeShop();}
    catch(refreshError){console.warn('Marketplace wallet display refresh failed after successful bump/restore',refreshError);refreshFailed=true;}
   }
   closeConfirm();busy=false;await load(tab);
   if(refreshFailed)setStatus(t('عملیات با موفقیت ثبت شد؛ نمایش موجودی به‌روزرسانی نشد. یک‌بار بازی را تازه‌سازی کن.','The operation succeeded, but the balance display did not refresh. Reload the game once.'),true);
  }catch(error){console.error('Marketplace action failed',error);els.confirmMessage.textContent=errorText(error);els.confirmMessage.classList.add('mm-market-error');}
  finally{busy=false;els.confirmAccept.disabled=false;els.confirmCancel.disabled=false;els.confirmAccept.textContent=t('تأیید','Confirm');}
 });
 return {load};
}
,'i').test(path))
   throw new Error('market_upload_invalid_response');
  return path;
 }
 function errorText(error){
  const m=String(error?.message||error||'');
  if(m.includes('insufficient_coins'))return t('موجودی سکه برای این عملیات کافی نیست.','Not enough coins for this action.');
  if(m.includes('invalid_market_channel_url'))return t('لینک کانال روبیکا معتبر نیست.','Invalid Rubika channel link.');
  if(m.includes('invalid_market_group_url'))return t('آیدی یا لینک گپ معتبر نیست.','Invalid group ID or link.');
  if(m.includes('market_idempotency_storage_unavailable'))return t('ذخیره امن درخواست ممکن نشد؛ فضای ذخیره‌سازی مرورگر را بررسی کن و دوباره تلاش کن.','Could not save the secure request token. Check browser storage and retry.');
  if(m.includes('invalid_market_image'))return t('تصویر معتبر نیست؛ دوباره انتخاب کن.','Invalid image; choose another.');
  if(m.includes('market_ad_restore_expired'))return t('مهلت بازگردانی این پست تمام شده است.','The post restoration period has ended.');
  if(m.includes('market_ad_not_found'))return t('پست پیدا نشد یا دیگر در دسترس نیست.','Post not found or no longer available.');
  if(m.includes('market_post_income_pending'))return t('ابتدا درآمد این پست را دریافت کن؛ سپس می‌توانی آن را حذف کنی.','Claim this post income before deleting it.');
  if(m.includes('market_post_income_empty'))return t('درآمد قابل دریافتی برای این پست وجود ندارد.','There is no post income available to claim.');
  if(m.includes('invalid_market_description'))return t('توضیحات پست را وارد کن؛ حداکثر ۱۵۰۰ نویسه.','Enter a post description (max 1,500 characters).');
  if(error instanceof TypeError||m==='Failed to fetch'||m.toLowerCase().includes('networkerror'))return t('ارتباط با سرور بارگذاری تصویر برقرار نشد؛ اتصال یا محدودیت مرورگر را بررسی کن.','Could not connect to the image upload server. Check the connection or browser restrictions.');
  if(Number(error?.status)===401||Number(error?.status)===403)return t('نشست حساب برای بارگذاری تصویر معتبر نیست؛ بازی را تازه‌سازی و دوباره وارد شو.','The account session is not authorized to upload this image. Refresh the game and sign in again.');
  if(Number(error?.status)===413)return t('حجم تصویر بیش از حد مجاز است.','The image is larger than the allowed limit.');
  if(Number(error?.status)>=500)return t('سرور بارگذاری تصویر موقتاً پاسخ‌گو نیست؛ کمی بعد دوباره تلاش کن.','The image upload server is temporarily unavailable. Try again shortly.');
  return t('عملیات انجام نشد. دوباره تلاش کن.','The operation failed. Please try again.');
 }
 document.addEventListener('click',event=>{if(event.target?.closest?.('#mmMarketplacePage button,#mmMarketplacePage a,#mmMarketFormOverlay button,#mmMarketFormOverlay a,#mmMarketConfirmOverlay button,#mmMarketConfirmOverlay a,.mm-market-owner-menu button'))playUiClickSound();},true);
 els.open?.addEventListener('click',()=>{playUiClickSound();activatePage('marketplace');});
 els.back?.addEventListener('click',event=>{event.preventDefault();event.stopPropagation();activatePage('clicker');document.getElementById('mmLeaderboardPage')?.classList.remove('page-active');document.getElementById('mmMarketplacePage')?.classList.remove('page-active');document.getElementById('mmClickerPage')?.classList.add('page-active');document.querySelector('.mm-nav-item[data-page="leaderboard"]')?.classList.remove('active');document.querySelector('.mm-nav-item[data-page="clicker"]')?.classList.add('active');});
 els.add?.addEventListener('click',()=>openForm());
 els.allTab?.addEventListener('click',()=>load('all'));els.mineTab?.addEventListener('click',()=>load('mine'));
 els.chooseImage?.addEventListener('click',()=>els.image.click());
 els.image?.addEventListener('change',()=>{
  const f=els.image.files?.[0]||null;selectedFile=f;if(!f)return;
  if(f.size>5242880||!['image/jpeg','image/png','image/webp','image/gif'].includes(f.type)){selectedFile=null;els.image.value='';setPreview('');setFormStatus(t('فرمت تصویر باید JPG، PNG، WEBP یا GIF و حداکثر ۵ مگابایت باشد.','Image must be JPG, PNG, WEBP or GIF and at most 5 MB.'),true);return;}
  setPreview(URL.createObjectURL(f));
 });
 els.cancel?.addEventListener('click',closeForm);
 els.overlay?.addEventListener('click',e=>{if(e.target===els.overlay&&!busy)closeForm();});
 els.form?.addEventListener('submit',async e=>{
  e.preventDefault();if(busy||!onlineReady())return;
  const description=els.description.value.trim(),channelRaw=els.channel.value.trim(),groupRaw=els.group.value.trim();
  if(!description){setFormStatus(t('توضیحات پست را وارد کن.','Enter a post description.'),true);return;}
  if(description.length>1500){setFormStatus(t('توضیحات حداکثر ۱۵۰۰ نویسه است.','Description is limited to 1,500 characters.'),true);return;}
  const channelUrl=normalizeChannel(channelRaw),groupUrl=normalizeGroup(groupRaw);
  if(channelRaw&&!channelUrl){setFormStatus(t('لینک کانال روبیکا معتبر نیست. شناسه یا لینک کانال را بررسی کن.','Invalid Rubika channel. Check the link or username.'),true);return;}
  if(groupRaw&&!groupUrl){setFormStatus(t('آیدی گپ یا لینک HTTPS معتبر وارد کن.','Enter a valid group ID or HTTPS link.'),true);return;}
  if(!editingAd&&!selectedFile){setFormStatus(t('انتخاب تصویر پست ضروری است.','A post image is required.'),true);return;}
  const wasEditing=Boolean(editingAd);busy=true;els.submit.disabled=true;els.cancel.disabled=true;els.chooseImage.disabled=true;els.submit.textContent=t('در حال ثبت…','Submitting…');
  let refreshFailed=false;
  try{
   let imagePath=editingAd?.image_path||'';
   if(wasEditing){
    const fileSig=selectedFile?[selectedFile.name,selectedFile.size,selectedFile.lastModified,selectedFile.type].join(':'):imagePath;
    const fingerprint=JSON.stringify(['edit',Number(editingAd.id),description,imagePath,channelUrl,groupUrl,fileSig]);
    const request=pendingRequest('edit_'+editingAd.id,fingerprint);
    imagePath=request.imagePath||imagePath;
    if(selectedFile&&!request.imagePath){imagePath=await uploadImage(selectedFile);request.setImagePath(imagePath);}
    await rpc('mm_market_update_ad',{p_ad_id:Number(editingAd.id),p_description:description,p_image_path:imagePath,p_channel_url:channelUrl||null,p_group_url:groupUrl||null,p_request_id:request.id});
    request.clear();
   }else{
    const f=selectedFile,fileSig=[f.name,f.size,f.lastModified,f.type].join(':');
    const fingerprint=JSON.stringify(['publish',description,channelUrl,groupUrl,fileSig]);
    const request=pendingRequest('publish',fingerprint);
    imagePath=request.imagePath;
    if(!imagePath){imagePath=await uploadImage(f);request.setImagePath(imagePath);}
    await rpc('mm_market_create_ad',{p_description:description,p_image_path:imagePath,p_channel_url:channelUrl||null,p_group_url:groupUrl||null,p_request_id:request.id});
    request.clear();
   }
   closeForm();await cleanupImages();
   try{await refreshUpgradeState();render();renderUpgradeShop();}
   catch(refreshError){console.warn('Marketplace wallet display refresh failed after successful charge',refreshError);refreshFailed=true;}
   busy=false;await load(tab);
   if(refreshFailed)setStatus(t('عملیات با موفقیت ثبت شد؛ نمایش موجودی به‌روزرسانی نشد. یک‌بار بازی را تازه‌سازی کن.','The operation succeeded, but the balance display did not refresh. Reload the game once.'),true);
  }catch(error){console.error('Marketplace ad submit failed',error);setFormStatus(errorText(error),true);}
  finally{busy=false;els.submit.disabled=false;els.cancel.disabled=false;els.chooseImage.disabled=false;if(els.overlay.classList.contains('is-open'))els.submit.textContent=editingAd?t('پرداخت ۵ میلیون و ذخیره','Pay 5M and save'):t('پرداخت ۴۰ میلیون و انتشار','Pay 40M and publish');}
 });
 function askConfirm(type,ad){
  pendingConfirm={type,ad};els.confirmTitle.textContent=type==='admin_delete'?t('حذف مدیریتی پست','Moderation delete'):type==='delete'?t('حذف پست','Delete post'):ad.status==='expired'?t('بازگردانی پست','Restore post'):t('بالا بردن پست','Bump post');
  const msg=type==='admin_delete'?t('این پست از بازار حذف می‌شود و دیگر برای بازیکنان نمایش داده نخواهد شد. ادامه می‌دهی؟','This post will be removed from the marketplace and no longer shown to players. Continue?'):type==='delete'?t('پست حذف می‌شود و هزینه انتشار ۴۰ میلیون سکه به شما برنمی‌گردد. ادامه می‌دهی؟','The ad will be deleted. Its 40M publishing fee will not be refunded. Continue?'):ad.status==='expired'?t('با پرداخت ۲۰ میلیون سکه، پست دوباره فعال می‌شود و ۷ روز اعتبار تازه می‌گیرد.','Pay 20M coins to reactivate the ad for a new 7-day period.'):t('با پرداخت ۲۰ میلیون سکه، پست به بالای فهرست منتقل می‌شود. تاریخ انقضا تغییر نمی‌کند.','Pay 20M coins to move the ad to the top. Expiry date will not change.');
  els.confirmMessage.textContent=englishDigits(msg);els.confirmMessage.classList.remove('mm-market-error');els.confirmOverlay.classList.add('is-open');els.confirmOverlay.setAttribute('aria-hidden','false');
 }
 function closeConfirm(){els.confirmOverlay.classList.remove('is-open');els.confirmOverlay.setAttribute('aria-hidden','true');pendingConfirm=null;}
 els.confirmCancel?.addEventListener('click',closeConfirm);
 els.confirmOverlay?.addEventListener('click',e=>{if(e.target===els.confirmOverlay)closeConfirm();});
 els.confirmAccept?.addEventListener('click',async()=>{
  const pending=pendingConfirm;if(!pending||busy)return;let refreshFailed=false;busy=true;els.confirmAccept.disabled=true;els.confirmCancel.disabled=true;els.confirmAccept.textContent=t('در حال انجام…','Processing…');
  try{
   if(pending.type==='delete'){await rpc('mm_market_delete_ad',{p_ad_id:Number(pending.ad.id)});await cleanupImages();}
   else if(pending.type==='admin_delete'){await rpc('mm_market_admin_delete_ad',{p_ad_id:Number(pending.ad.id)});await cleanupImages();}
   else{
    const req=pendingRequest('bump_'+pending.ad.id,String(pending.ad.id));
    await rpc('mm_market_bump_ad',{p_ad_id:Number(pending.ad.id),p_request_id:req.id});req.clear();
    try{await refreshUpgradeState();render();renderUpgradeShop();}
    catch(refreshError){console.warn('Marketplace wallet display refresh failed after successful bump/restore',refreshError);refreshFailed=true;}
   }
   closeConfirm();busy=false;await load(tab);
   if(refreshFailed)setStatus(t('عملیات با موفقیت ثبت شد؛ نمایش موجودی به‌روزرسانی نشد. یک‌بار بازی را تازه‌سازی کن.','The operation succeeded, but the balance display did not refresh. Reload the game once.'),true);
  }catch(error){console.error('Marketplace action failed',error);els.confirmMessage.textContent=errorText(error);els.confirmMessage.classList.add('mm-market-error');}
  finally{busy=false;els.confirmAccept.disabled=false;els.confirmCancel.disabled=false;els.confirmAccept.textContent=t('تأیید','Confirm');}
 });
 return {load};
}
