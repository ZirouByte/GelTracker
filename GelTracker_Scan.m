function [frames, refPath, info] = geltracker_scan(folder, pdfDPI, includeRef)
% GELTRACKER_SCAN  Find the reference + load-step images in a folder, and
% turn any PDFs into page images first.
%
% Handles .jpg .jpeg .png .tif .tiff .bmp natively. For .pdf it tries, in order:
%   1) BUILT-IN extraction - if the PDF simply wraps a photo (the usual case
%      for camera/microscope/scanner exports), the embedded JPEG is pulled
%      straight out. No extra software needed.
%   2) An external converter - pdftoppm (poppler), magick (ImageMagick), or
%      Ghostscript (gs / gswin64c). Only used if step 1 finds nothing, and
%      each candidate is version-checked first so Windows' unrelated
%      convert.exe (a disk utility) can never be picked by mistake.
% Page images are cached in a "pdf_pages" subfolder (delete it to redo). If
% the data folder is read-only (e.g. inside Program Files), the cache goes to
% a temp folder instead.
%
% ------------------------------------------------------------------ USAGE
%   [frames, refPath, info] = geltracker_scan(folder)
%   [frames, refPath, info] = geltracker_scan(folder, 300, true)
%
% INPUTS
%   folder      folder holding the reference + load-step images/PDFs
%   pdfDPI      rasterization resolution, external converter only (default 300)
%   includeRef  true (default) to return the reference as frame 1
%
% OUTPUTS
%   frames   1xN struct array: .path .name .src .page
%   refPath  full path to the reference image
%   info     struct: .pdfCount .pageCount .tool .pdfDir .refName .message
%
% ------------------------------------------------------- HOW THE REFERENCE
%   1) a file named  reference.*  (reference.jpg / .tif / .png / .pdf ...)
%   2) otherwise, if the folder holds exactly ONE multi-page PDF and no other
%      images, page 1 of that PDF is used as the reference
%   3) otherwise the FIRST image in natural order is used as the baseline
%      (reported in info.message), so timestamp-named exports just work.

    if nargin < 2 || isempty(pdfDPI),     pdfDPI     = 300;  end
    if nargin < 3 || isempty(includeRef), includeRef = true; end
    if ~isfolder(folder)
        error('geltracker_scan:folder', 'Not a folder: %s', folder);
    end

    info = struct('pdfCount',0, 'pageCount',0, 'tool','', 'pdfDir','', ...
                  'refName','', 'message','');

    % ---------- collect plain raster images ----------
    rasterExts = {'*.jpg','*.jpeg','*.png','*.tif','*.tiff','*.bmp'};
    listing = [];
    for k = 1:numel(rasterExts)
        listing = [listing; dir(fullfile(folder, rasterExts{k}))]; %#ok<AGROW>
    end
    if ~isempty(listing), listing = listing(~[listing.isdir]); end

    pdfList = dir(fullfile(folder, '*.pdf'));
    if ~isempty(pdfList), pdfList = pdfList(~[pdfList.isdir]); end
    info.pdfCount = numel(pdfList);

    entries = struct('path',{},'name',{},'src',{},'page',{});
    n = 0;
    for k = 1:numel(listing)
        n = n + 1;
        entries(n).path = fullfile(folder, listing(k).name);
        entries(n).name = listing(k).name;
        entries(n).src  = listing(k).name;
        entries(n).page = 1;
    end

    % ---------- turn PDFs into page images ----------
    if ~isempty(pdfList)
        pdfDir = pickCacheDir(folder);
        info.pdfDir = pdfDir;
        tool = '';                       % found lazily, only if needed
        usedBuiltin = false;

        for k = 1:numel(pdfList)
            pdfPath = fullfile(folder, pdfList(k).name);
            [~, base] = fileparts(pdfList(k).name);

            pages = cachedPages(pdfDir, base);          % already converted?
            if isempty(pages)
                pages = extractEmbeddedImages(pdfPath, pdfDir);   % built-in
                if ~isempty(pages)
                    usedBuiltin = true;
                else
                    if isempty(tool)
                        tool = findPDFConverter();
                        if isempty(tool)
                            error('geltracker_scan:nopdftool', ...
                                ['Could not read "%s".\n\n' ...
                                 'It is not a simple image-in-a-PDF, so it needs a ' ...
                                 'PDF converter, and none was found.\n' ...
                                 'Either install ONE of these and restart MATLAB:\n' ...
                                 '   poppler (pdftoppm) | ImageMagick (magick) | Ghostscript (gswin64c)\n' ...
                                 'or simply export your images as .tif / .png / .jpg instead of .pdf.'], ...
                                pdfList(k).name);
                        end
                    end
                    pages = rasterizePDF(pdfPath, pdfDir, pdfDPI, tool);
                end
            end

            for q = 1:numel(pages)
                [~, pn, pe] = fileparts(pages{q});
                n = n + 1;
                entries(n).path = pages{q};
                entries(n).name = [pn pe];
                entries(n).src  = pdfList(k).name;
                entries(n).page = q;
            end
            info.pageCount = info.pageCount + numel(pages);
        end

        if ~isempty(tool)
            info.tool = tool;
        elseif usedBuiltin
            info.tool = 'built-in PDF image extractor';
        else
            info.tool = 'cached pages';
        end
    end

    if isempty(entries)
        error('geltracker_scan:noimages', 'No images or PDFs found in %s', folder);
    end

    % ---------- identify the reference ----------
    baseNames = cell(1, numel(entries));
    for k = 1:numel(entries)
        [~, baseNames{k}] = fileparts(entries(k).name);
    end
    isRef      = ~cellfun('isempty', regexpi(baseNames, '^reference(_p0*1)?$', 'once'));
    isRefExtra = ~cellfun('isempty', regexpi(baseNames, '^reference_p\d+$',    'once')) & ~isRef;

    if any(isRef)
        refIdx = find(isRef, 1);
        refEnt = entries(refIdx);
        keep   = true(1, numel(entries));
        keep(refIdx)     = false;
        keep(isRefExtra) = false;
        frames = entries(keep);
        if any(isRefExtra)
            info.message = 'reference PDF has extra pages; only page 1 was used as the reference.';
        end
    elseif numel(pdfList) == 1 && isempty(listing) && numel(entries) >= 2
        [~, ord] = sort([entries.page]);
        entries  = entries(ord);
        refEnt   = entries(1);
        frames   = entries(2:end);
        info.message = 'No reference.* found - using page 1 of the PDF as the reference.';
    else
        % No file named "reference" - use the first image in natural order as
        % the baseline. That matches how the results are reported anyway
        % (every change is measured against frame 1).
        ordAll  = natsortidx({entries.name});
        entries = entries(ordAll);
        refEnt  = entries(1);
        frames  = entries(2:end);
        info.message = sprintf(['No file named "reference" - using "%s" ' ...
            '(first image) as the baseline. Rename a file to reference.* to ' ...
            'choose a different one.'], refEnt.name);
    end

    if isempty(frames)
        error('geltracker_scan:noframes', 'Found the reference but no load-step images.');
    end

    % ---------- natural order, reference first ----------
    frames  = frames(natsortidx({frames.name}));
    refPath = refEnt.path;
    info.refName = refEnt.name;
    if includeRef
        frames = [refEnt, frames];
    end
end

% =========================================================================
function d = pickCacheDir(folder)
% Use <folder>/pdf_pages when writable; otherwise fall back to a temp folder
% (data kept inside Program Files, for example, is not writable).
    d = fullfile(folder, 'pdf_pages');
    if isfolder(d), return; end
    [ok, ~] = mkdir(d);
    if ok, return; end
    safe = regexprep(folder, '[^A-Za-z0-9]', '_');
    if numel(safe) > 60, safe = safe(end-59:end); end
    d = fullfile(tempdir, 'geltracker_pdf_pages', safe);
    if ~isfolder(d), mkdir(d); end
    warning('geltracker_scan:readonly', ...
        ['The data folder is not writable, so converted PDF pages go to:\n  %s\n' ...
         'Consider moving your data somewhere like Documents.'], d);
end

% =========================================================================
function pages = cachedPages(outDir, base)
% Return already-converted page files for BASE, if any.
    pages = {};
    for ext = {'.png','.jpg'}
        f = dir(fullfile(outDir, [base '_p*' ext{1}]));
        if ~isempty(f)
            nm = {f.name}; nm = nm(natsortidx(nm));
            pages = cell(1, numel(nm));
            for q = 1:numel(nm), pages{q} = fullfile(outDir, nm{q}); end
            return;
        end
    end
end

% =========================================================================
function pages = extractEmbeddedImages(pdfPath, outDir)
% Pull JPEG images straight out of a PDF, no external software required.
% Works when the PDF just wraps photos (typical camera/microscope/scanner
% export). Returns {} if the PDF stores its images another way.
    pages = {};
    fid = fopen(pdfPath, 'r');
    if fid < 0, return; end
    raw = fread(fid, inf, '*uint8'); fclose(fid);
    raw = raw(:).';
    if isempty(raw), return; end

    s   = char(raw);
    hits = strfind(s, 'DCTDecode');        % DCTDecode == embedded JPEG
    if isempty(hits), return; end

    [~, base] = fileparts(pdfPath);
    q = 0;
    for h = hits
        sIdx = strfind(s(h:end), 'stream');
        if isempty(sIdx), continue; end
        p = h + sIdx(1) - 1 + numel('stream');
        while p <= numel(raw) && (raw(p) == 13 || raw(p) == 10), p = p + 1; end
        eIdx = strfind(s(p:end), 'endstream');
        if isempty(eIdx), continue; end
        chunk = raw(p : p + eIdx(1) - 2);

        % trim to the JPEG start/end markers (FFD8 ... FFD9)
        a = find(chunk(1:end-1) == 255 & chunk(2:end) == 216, 1, 'first');
        b = find(chunk(1:end-1) == 255 & chunk(2:end) == 217, 1, 'last');
        if isempty(a) || isempty(b) || b <= a, continue; end
        jpg = chunk(a : b+1);

        q = q + 1;
        outFile = fullfile(outDir, sprintf('%s_p%03d.jpg', base, q));
        fo = fopen(outFile, 'w');
        if fo < 0, q = q - 1; continue; end
        fwrite(fo, jpg, 'uint8'); fclose(fo);

        try                                   % keep only what MATLAB can read
            imfinfo(outFile);
            pages{end+1} = outFile; %#ok<AGROW>
        catch
            delete(outFile); q = q - 1;
        end
    end
end

% =========================================================================
function tool = findPDFConverter()
% Return a VERIFIED PDF rasterizer command, or '' if none is available.
% Each candidate is version-probed, so Windows' convert.exe (a disk utility
% that has nothing to do with images) is never mistaken for ImageMagick.
    tool = '';
    cands = {'pdftoppm','magick','gswin64c','gswin32c','gs'};
    if ~ispc, cands = [cands, {'convert'}]; end   % 'convert' is safe off-Windows

    if ispc, q = 'where "%s"'; else, q = 'command -v "%s"'; end
    for k = 1:numel(cands)
        [st, ~] = system(sprintf(q, cands{k}));
        if st == 0 && verifyTool(cands{k})
            tool = cands{k}; return;
        end
    end

    % Common install locations that MATLAB's PATH often misses.
    extra = {'/usr/local/bin','/opt/homebrew/bin','/usr/bin','/opt/local/bin', ...
             'C:\Program Files\ImageMagick', 'C:\Program Files\gs', ...
             'C:\Program Files\poppler\bin', 'C:\Program Files (x86)\poppler\bin'};
    for a = 1:numel(extra)
        if ~isfolder(extra{a})
            hits = dir([extra{a} '*']);        % e.g. ...\gs\gs10.02.1\bin
            for hh = 1:numel(hits)
                if hits(hh).isdir
                    cand = findInTree(fullfile(hits(hh).folder, hits(hh).name), cands);
                    if ~isempty(cand), tool = cand; return; end
                end
            end
            continue;
        end
        cand = findInTree(extra{a}, cands);
        if ~isempty(cand), tool = cand; return; end
    end
end

% =========================================================================
function cand = findInTree(root, cands)
% Look for any candidate executable directly in ROOT or in ROOT\bin.
    cand = '';
    roots = {root, fullfile(root,'bin')};
    if ispc, exeExt = '.exe'; else, exeExt = ''; end
    for r = 1:numel(roots)
        if ~isfolder(roots{r}), continue; end
        for k = 1:numel(cands)
            p = fullfile(roots{r}, [cands{k} exeExt]);
            if isfile(p) && verifyTool(p)
                cand = p; return;
            end
        end
    end
end

% =========================================================================
function ok = verifyTool(cmd)
% Confirm CMD really is the PDF tool we think it is, by reading its version.
    ok = false;
    [~, name] = fileparts(cmd);
    switch lower(name)
        case 'pdftoppm'
            [~, out] = system(sprintf('"%s" -v', cmd));
            ok = contains(lower(out), 'pdftoppm');
        case {'magick','convert'}
            [~, out] = system(sprintf('"%s" -version', cmd));
            ok = contains(lower(out), 'imagemagick');
        case {'gs','gswin64c','gswin32c'}
            [st, out] = system(sprintf('"%s" --version', cmd));
            ok = (st == 0) && ~isempty(regexp(strtrim(out), '^\d+\.\d+', 'once'));
    end
end

% =========================================================================
function pages = rasterizePDF(pdfPath, outDir, dpi, tool)
% Convert every page of PDFPATH to <base>_pNNN.png inside OUTDIR.
    [~, base] = fileparts(pdfPath);
    [~, toolName] = fileparts(tool);
    prefix = fullfile(outDir, [base '_raw']);

    switch lower(toolName)
        case 'pdftoppm'
            cmd = sprintf('"%s" -png -r %d "%s" "%s"', tool, dpi, pdfPath, prefix);
        case {'magick','convert'}
            cmd = sprintf('"%s" -density %d "%s" "%s-%%03d.png"', ...
                          tool, dpi, pdfPath, prefix);
        case {'gs','gswin64c','gswin32c'}
            cmd = sprintf(['"%s" -q -dNOPAUSE -dBATCH -sDEVICE=png16m -r%d ' ...
                           '-sOutputFile="%s-%%03d.png" "%s"'], ...
                          tool, dpi, prefix, pdfPath);
        otherwise
            error('geltracker_scan:tool', 'Unrecognized PDF tool: %s', toolName);
    end

    [st, msg] = system(cmd);
    if st ~= 0
        error('geltracker_scan:pdffail', ...
            'PDF conversion failed for %s\nCommand: %s\n%s', pdfPath, cmd, msg);
    end

    raw = dir([prefix '*.png']);
    if isempty(raw)
        error('geltracker_scan:pdfempty', ...
            'PDF conversion produced no pages for %s', pdfPath);
    end
    nm = {raw.name}; nm = nm(natsortidx(nm));
    pages = cell(1, numel(nm));
    for q = 1:numel(nm)
        newName = sprintf('%s_p%03d.png', base, q);
        movefile(fullfile(outDir, nm{q}), fullfile(outDir, newName));
        pages{q} = fullfile(outDir, newName);
    end
end

% =========================================================================
function idx = natsortidx(names)
% Sort filenames by the LAST number in each name (so 2 < 10); if any name has
% no number, fall back to plain alphabetical for the whole set.
    m = numel(names); key = nan(m,1);
    for k = 1:m
        tok = regexp(names{k}, '\d+', 'match');
        if ~isempty(tok), key(k) = str2double(tok{end}); end
    end
    if all(~isnan(key))
        [~, idx] = sort(key);
    else
        [~, idx] = sort(lower(names));
    end
end
