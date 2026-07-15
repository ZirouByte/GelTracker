function out = geltracker_core(folder, varargin)
% GELTRACKER_CORE  Standalone DIC (Steps 3-4 only).
% Pick 4 regions (R1-R4) on a reference image, then track them across a
% folder of load-step images and return the R1-R2 and R3-R4 distances (in
% original pixels) for every image -- exactly what Step 3 + Step 4 produce.
%
% ------------------------------------------------------------------ USAGE
%   out = geltracker_core;                 % prompts you to pick the folder
%   out = geltracker_core('C:\path\to\data');
%   out = geltracker_core(folder, 'ScaleFactor', 2, 'ShowOverlays', true);
%   out = geltracker_core(folder, 'Rects', savedRects);   % reuse previous ROIs
%
% ------------------------------------------------------- FOLDER CONTENTS
%   - ONE reference image named  reference.jpg  (or .png/.jpeg/.tif/.bmp)
%   - the load-step images (any names; processed in natural order)
%
% ------------------------------------------------------------- RETURNS
%   out.files       Nx1 image filenames, in order
%   out.dist12      Nx1 distance R1-R2  (original pixels)
%   out.dist34      Nx1 distance R3-R4  (original pixels)
%   out.centroids   Nx8 [R1x R1y R2x R2y R3x R3y R4x R4y] (original pixels)
%   out.confidence  Nx4 match quality per ROI (0-1; low => weak/bad track)
%   out.rects       4x4 reference ROI boxes [x y w h] (upscaled pixels)
%   out.scale       scale factor used
%   out.table       all of the above as a MATLAB table
%
% Also writes to the folder:  dic_results.csv, dic_results.mat,
% dic_curves.png (the two distances vs image number), and -- if
% 'ShowOverlays' is true -- an \overlays subfolder with an annotated image
% per frame.
%
% The method matches the app: grayscale, upscale by ScaleFactor (default 2)
% for sub-pixel accuracy, normalized 2-D cross-correlation (normxcorr2) to
% locate each region, then distances divided back to original pixels.

    % ---------- options ----------
    p = inputParser;
    p.addParameter('ScaleFactor', 2, @(x)isnumeric(x)&&isscalar(x)&&x>=1);
    p.addParameter('ShowOverlays', false, @(x)islogical(x)||ismember(x,[0 1]));
    p.addParameter('Rects', [], @(x)isempty(x)||isequal(size(x),[4 4]));
    p.parse(varargin{:});
    scaleFactor  = p.Results.ScaleFactor;
    showOverlays = logical(p.Results.ShowOverlays);
    rects        = p.Results.Rects;

    % ---------- folder ----------
    if nargin < 1 || isempty(folder)
        folder = uigetdir(pwd, 'Select the folder with reference + load-step images');
        if isequal(folder, 0), out = []; disp('Cancelled.'); return; end
    end
    if ~isfolder(folder), error('geltracker_core:folder', 'Not a folder: %s', folder); end

    % ---------- find reference + image list ----------
    exts = {'*.jpg','*.jpeg','*.png','*.tif','*.tiff','*.bmp'};
    files = [];
    for k = 1:numel(exts), files = [files; dir(fullfile(folder, exts{k}))]; end %#ok<AGROW>
    if isempty(files), error('geltracker_core:noimages', 'No images found in %s', folder); end
    names = {files.name};

    isRef = ~cellfun('isempty', regexpi(names, '^reference\.', 'once'));
    if ~any(isRef)
        error('geltracker_core:noref', ...
            'No reference image found. Name it "reference.jpg" (or .png/.tif).');
    end
    refName  = names{find(isRef,1)};
    imgNames = names(~isRef);
    imgNames = imgNames(natsortidx(imgNames));      % natural order (0001,0002,...)
    N = numel(imgNames);
    if N < 1, error('geltracker_core:noframes', 'Found the reference but no load-step images.'); end

    % ---------- load & upscale reference ----------
    refImg = imresize(loadGray(fullfile(folder, refName)), scaleFactor, 'lanczos3');

    % ---------- pick 4 ROIs (or reuse) ----------
    if isempty(rects)
        rects = zeros(4,4);
        f = figure('Name','Select ROIs on the reference'); imshow(refImg); hold on;
        for i = 1:4
            title(sprintf('Draw region R%d (click-drag a box)', i));
            rects(i,:) = round(getrect);
            rectangle('Position', rects(i,:), 'EdgeColor','g', 'LineWidth',2);
            text(rects(i,1), rects(i,2)-10, sprintf('R%d',i), 'Color','g','FontWeight','bold');
        end
        pause(0.4); if isvalid(f), close(f); end
    end
    regions = cell(1,4);
    for j = 1:4
        t = imcrop(refImg, rects(j,:));
        if size(t,3) > 1, t = rgb2gray(t); end
        regions{j} = t;
    end

    % ---------- track across all images ----------
    centroids = zeros(N,8);        % original-pixel [R1x R1y ... R4x R4y]
    conf      = zeros(N,4);
    dist12    = zeros(N,1);
    dist34    = zeros(N,1);
    if showOverlays
        ovDir = fullfile(folder,'overlays'); if ~isfolder(ovDir), mkdir(ovDir); end
    end

    fprintf('DIC tracking %d images (scale %dx)...\n', N, scaleFactor);
    for i = 1:N
        img = imresize(loadGray(fullfile(folder, imgNames{i})), scaleFactor, 'lanczos3');

        cen = zeros(4,2);          % upscaled-pixel centroids
        for j = 1:4
            template = regions{j};
            [tH, tW] = size(template);
            c = normxcorr2(template, img);
            [maxc, imax] = max(c(:));
            [ypeak, xpeak] = ind2sub(size(c), imax);
            xmin = xpeak - tW + 1;  ymin = ypeak - tH + 1;   % top-left of match
            cen(j,:) = [xmin + tW/2, ymin + tH/2];           % center
            conf(i,j) = maxc;
        end

        % distances in original pixels (upscaled distance / scale)
        dist12(i) = norm(cen(2,:) - cen(1,:)) / scaleFactor;
        dist34(i) = norm(cen(4,:) - cen(3,:)) / scaleFactor;
        centroids(i,:) = reshape((cen ./ scaleFactor).', 1, 8);

        if showOverlays
            fig = figure('Visible','off'); imshow(img); hold on;
            for j = 1:4
                [tH,tW] = size(regions{j});
                rectangle('Position',[cen(j,1)-tW/2, cen(j,2)-tH/2, tW, tH], ...
                    'EdgeColor','g','LineWidth',1);
                text(cen(j,1)-tW/2, cen(j,2)-tH/2-5, sprintf('R%d',j),'Color','y');
            end
            line(cen(1:2,1),cen(1:2,2),'Color','r','LineWidth',2);
            line(cen(3:4,1),cen(3:4,2),'Color','b','LineWidth',2);
            [~,base] = fileparts(imgNames{i});
            exportgraphics(gca, fullfile(ovDir,[base '_overlay.png']), 'Resolution',150);
            close(fig);
        end

        if any(conf(i,:) < 0.5)
            fprintf('  %3d/%d  %-20s  d12=%.2f d34=%.2f  (LOW match: %s)\n', ...
                i, N, imgNames{i}, dist12(i), dist34(i), mat2str(round(conf(i,:),2)));
        else
            fprintf('  %3d/%d  %-20s  d12=%.2f d34=%.2f px\n', ...
                i, N, imgNames{i}, dist12(i), dist34(i));
        end
    end

    % ---------- assemble output ----------
    out = struct();
    out.files      = imgNames(:);
    out.dist12     = dist12;
    out.dist34     = dist34;
    out.centroids  = centroids;
    out.confidence = conf;
    out.rects      = rects;
    out.scale      = scaleFactor;
    out.table = table((1:N).', imgNames(:), dist12, dist34, ...
        centroids(:,1),centroids(:,2),centroids(:,3),centroids(:,4), ...
        centroids(:,5),centroids(:,6),centroids(:,7),centroids(:,8), ...
        min(conf,[],2), ...
        'VariableNames', {'index','file','dist12_px','dist34_px', ...
        'R1x','R1y','R2x','R2y','R3x','R3y','R4x','R4y','min_match'});

    % ---------- save results ----------
    try, writetable(out.table, fullfile(folder,'dic_results.csv')); catch, end
    try, save(fullfile(folder,'dic_results.mat'), 'out'); catch, end

    % ---------- deformation plot ----------
    try
        fig = figure('Color','w','Name','DIC distances');
        plot(1:N, dist12, '-o', 'LineWidth',1.5); hold on;
        plot(1:N, dist34, '-s', 'LineWidth',1.5);
        xlabel('Image number'); ylabel('Distance [original pixels]');
        title('Tracked distances across load steps');
        legend({'R1-R2','R3-R4'}, 'Location','best'); grid on;
        exportgraphics(gca, fullfile(folder,'dic_curves.png'), 'Resolution',200);
    catch
    end

    fprintf('\nDone. Wrote dic_results.csv, dic_results.mat, dic_curves.png to:\n  %s\n', folder);
end

% =========================================================================
function g = loadGray(fpath)
% Read an image as an 8-bit grayscale uint8, robust to RGB, RGBA, 16-bit,
% and multi-page TIFFs (uses the first page). Keeps normxcorr2 well-behaved.
    g = imread(fpath);                 % (first page for multi-page TIFFs)
    if ndims(g) > 2, g = g(:,:,1:min(3,size(g,3))); end   % drop alpha, keep <=3
    if size(g,3) == 3, g = rgb2gray(g); end
    if size(g,3) > 1,  g = g(:,:,1);   end                % any leftover planes
    if ~isa(g,'uint8'), g = im2uint8(g); end              % 16-bit/double -> uint8
end

% =========================================================================
function idx = natsortidx(names)
% Sort filenames by the LAST number in each name (so 2 < 10); if a name has
% no number, fall back to plain alphabetical for the whole set.
    n = numel(names); key = nan(n,1);
    for k = 1:n
        tok = regexp(names{k}, '\d+', 'match');
        if ~isempty(tok), key(k) = str2double(tok{end}); end
    end
    if all(~isnan(key))
        [~, idx] = sort(key);
    else
        [~, idx] = sort(lower(names));
    end
end
