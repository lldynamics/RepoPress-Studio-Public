'use strict';

(() => {
  const defaults = { format:'original', quality:82, dimension:1920 };
  function options(value) {
    return {
      format:['jpeg','webp','png'].includes(value?.format) ? value.format : 'original',
      quality:Math.min(100,Math.max(30,Number(value?.quality) || defaults.quality)),
      dimension:Math.min(6000,Math.max(320,Number(value?.dimension) || defaults.dimension))
    };
  }
  function distance(a,b) {
    return a.reduce((sum,n,i)=>sum + Math.abs(n-b[i]),0)/a.length;
  }
  function connect(ctx) {
    const {ui, modal, api, notice}=ctx;
    const {read,write,field,button,node}=window.RepoPressFlow;
    const Areas=window.RepoPressAreas;
    const key=()=> 'repopress.images.'+ctx.scope();
    const settings=()=>options(read(key(),{}));
    const webp=()=>read(key()+'.autoWebP',read('repopress.autoWebP',0)===1);
    const setWebp=active=>write(key()+'.autoWebP',active);
    const linux=document.documentElement.dataset.workbenchHost==='linux';
    function preferences() {
      const site=key(), config=settings(), dlg=modal('image-preset',ui('图片预设'));
      const format=node('select'), quality=node('input'), dimension=node('input');
      format.add(new Option(ui('原图（超限时自动压缩）'),'original'));
      for (const f of ['jpeg','webp','png']) format.add(new Option(f.toUpperCase(),f));
      format.value=config.format;
      quality.type=dimension.type='number';
      quality.min='30';quality.max='100';quality.value=config.quality;
      dimension.min='320';dimension.max='6000';dimension.value=config.dimension;
      format.onchange=()=>{
        quality.disabled=['original','png'].includes(format.value);
        dimension.disabled=format.value==='original';
      };
      format.onchange();
      dlg.append(node('p',ui('仅用于本站点。指定格式会重新编码静态图片，SVG 保留原样。'),'muted'),
        field(ui('上传格式'),format),field(ui('质量（30–100）'),quality),field(ui('最长边（像素）'),dimension),
        button(ui('保存'),()=>{
          if (!dimension.reportValidity() || !quality.reportValidity() || site!==key()) return;
          if (!write(site,options({format:format.value,quality:quality.value,dimension:dimension.value})))
            return notice(ui('浏览器无法保存偏好。'),true);
          dlg.close();
        },'primary'));
      dlg.showModal();
    }

    async function prepare(file,allowSVG=false) {
      const {format,quality,dimension}=settings();
      const fallback=()=>Areas.prepareImageUpload(file,{allowSVG});
      if (format==='original' || !/\.(png|jpe?g|webp|hei[cf])$/i.test(file.name || '')) return fallback();
      const decoded=await Areas.decodeImageForCanvas(file);
      if (!decoded) throw new Error(ui('无法读取所选图片。'));
      try {
        const canvas=node('canvas'), scale=Math.min(1,dimension/Math.max(decoded.width,decoded.height));
        canvas.width=Math.max(1,Math.round(scale*decoded.width));
        canvas.height=Math.max(1,Math.round(scale*decoded.height));
        const c=canvas.getContext('2d');
        if (format==='jpeg') { c.fillStyle='white';c.fillRect(0,0,canvas.width,canvas.height); }
        c.drawImage(decoded.source,0,0,canvas.width,canvas.height);
        const mime='image/'+format;
        const result=await new Promise(resolve=>canvas.toBlob(resolve,mime,quality/100));
        if (!result || result.type!==mime || result.size > 6*1024*1024)
          throw new Error(ui('无法按预设生成 6 MiB 以内的图片，请调整格式或尺寸。'));
        return {file:result,name:file.name.replace(/\.[^.]+$/,format==='jpeg'?'.jpg':'.'+format),
          size:result.size,originalSize:file.size,compressed:result.size<file.size};
      } finally {decoded.cleanup();}
    }
    function confirm(title,rows,submit) {
      const dlg=modal('image-review',title);
      return new Promise(resolve=>{
        dlg.onclose=()=>resolve(dlg.returnValue==='ok');
        dlg.append(...rows.map(row=>node('p',row)),button(submit,()=>dlg.close('ok'),'primary'));
        dlg.showModal();
      });
    }
    async function batch(files,{directory,scope,isCurrent,size}) {
      const site=key(), session=ctx.session(), active=()=>isCurrent() && site===key() && session===ctx.session();
      const prepared=[],errors=[];
      const autoWebP=linux && settings().format==='original' && webp();
      for (const f of files) {
        if (!active()) return;
        try {
          const p=await prepare(f,true);
          if (!p) throw new Error(ui('无法读取所选图片。'));
          prepared.push(p);
        } catch(e) {errors.push(f.name+' · '+e.message);}
      }
      const sum=attr=>size(prepared.reduce((n,p)=>n+p[attr],0));
      const details=prepared.map(p=>p.name+' · '+size(p.originalSize)+' → '+size(p.size));
      if (!active()) return;
      if (!prepared.length) return notice(errors.join('；'),true);
      if (!await confirm(ui('导入预览'),[directory+' · '+sum('originalSize')+' → '+sum('size'),
        ...details,...errors,...(autoWebP?[ui('服务器将尝试转为 WebP，实际大小以导入结果为准。')]:[])],ui('确认导入'))) return;
      let lastPath, imported=0, bytes=0;
      for (const {file,name} of prepared) {
        if (!active()) return;
        try {
          const data=await Areas.fileToBase64(file);
          if (!active()) return;
          const result=await api('media/import',{directory,scope,name,data,autoRename:true,allowSVG:true,autoWebP});
          lastPath=result.path;imported++;bytes+=result.bytes || file.size;
        } catch (e) {errors.push(name+' · '+e.message);}
      }
      if (active()) {
        notice(ui("已导入 ")+imported+ui(" 张。")+size(bytes)+' '+errors.join('；'),!!errors.length);
        return lastPath;
      }
    }
    function replaceButton(item,scope,run,isCurrent,refresh,size) {
      const control=button(ui('替换原图'),()=>{
        const input=node('input');
        input.type='file';input.accept='image/png,image/jpeg,image/webp';
        input.onchange=()=>run(async()=>{
          const file=input.files[0];
          if (!file || !isCurrent()) return;
          if (file.size>6*1024*1024) throw new Error(ui('请选择同格式且不超过 6 MiB 的图片。'));
          const request={scope,name:file.name,data:await Areas.fileToBase64(file),replacePath:item.path};
          if (!isCurrent()) return;
          const plan=await api('media/import',request);
          if (!isCurrent() || !plan.review) return;
          const rows=[item.path+' · '+size(plan.before)+' → '+size(plan.after),
            ui('将覆盖原图，以下已识别引用会同时改变。'),...plan.articles.map(a=>a.title || a.id)];
          if (!await confirm(ui('替换影响'),rows,ui('确认替换')) || !isCurrent()) return;
          await api('media/import',{...request,review:plan.review,confirmReplace:true});
          if (isCurrent()) await refresh(item.path);
        },true);
        input.click();
      });
      control.hidden=!linux || !/\.(png|jpe?g|webp)$/i.test(item.path);
      return control;
    }
    async function similar(items,imageSource,open,isCurrent) {
      const dlg=modal('image-similar',ui('本页相似图片'));
      const progress=node('p',ui('比对中…'));
      dlg.append(progress);dlg.showModal();
      const candidates=items.filter(i=>i.previewable), found=[];
      let failed=0, pairs=0;
      for (const item of candidates) {
        if (!dlg.open || !isCurrent()) return;
        try {
          const image=new Image();
          image.src=await imageSource(item,true);
          await image.decode();
          if (!dlg.open || !isCurrent()) return;
          const canvas=node('canvas');canvas.width=canvas.height=8;
          const c=canvas.getContext('2d');c.drawImage(image,0,0,8,8);
          const pixels=c.getImageData(0,0,8,8).data;
          const match=found.find(other=>distance(other.pixels,pixels)<9);
          if (match) {
            const row=node('div',null,'tool-picks');
            for (const ref of [match.item,item])
              row.append(button(ref.name,()=>{dlg.close();open(ref);}));
            dlg.append(row);pairs++;
          }
          found.push({pixels,item});
        } catch {failed++;}
      }
      progress.textContent=ui('疑似相似，需人工确认')+' · '+pairs+' / '+candidates.length+
        (failed?' · '+ui('无法预览')+' '+failed:'');
    }
    window.addEventListener('workbench-disconnect',()=>{
      for(const id of ['image-review','image-preset','image-similar']) ctx.$(id)?.close();
    });
    return {prepare,preferences,webp,setWebp,batch,similar,replaceButton,settings};
  }
  const exported={connect,options,distance};
  if (typeof window!=='undefined') window.RepoPressAssets=exported;
  if (typeof module!=='undefined') module.exports=exported;
})();
