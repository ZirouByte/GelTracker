function out = geltracker_core(folder, varargin)
% GELTRACKER_CORE  Standalone DIC (Steps 3-4 only).
% Pick 4 markers on a reference image, then track them across every image in
% the folder and return the HORIZONTAL separations of the top pair (R1-R2) and
% the bottom pair (R3-R4), plus the change in those separations, in original
% pixels -- exactly what Step 3 + Step 4 produce.
%
% Markers are assigned by POSITION, not draw order:
%   R1 = top-left, R2 = top-right, R3 = bottom-left, R4 = bottom-right.
% The reference image is analyzed as frame 1 (its own baseline), so ALL images
% in the folder appear in the results.
%
% ------------------------------------------------------------------ USAGE
%   out = geltracker_core;                 % prompts you to pick the folder
%   out = geltracker_core('C:\path\to\data');
%   out = geltracker_core(folder, 'ScaleFactor', 2, 'ShowOverlays', true);
%   out = geltracker_core(folder, 'Rects', savedRects);   % reuse previous ROIs
%   out = geltracker_core(folder, 'IncludeReference', false);  % skip the reference
%
% ------------------------------------------------------- FOLDER CONTENTS
%   - ONE reference image named  reference.jpg  (or .png/.jpeg/.tif/.bmp)
%   - the load-step images (any names; processed in natural order)
%
% ------------------------------------------------------------- RETURNS
%   out.files       Nx1 image filenames, in order (reference first)
%   out.dist12      Nx1 HORIZONTAL distance R1-R2, top pair    (original px)
%   out.dist34      Nx1 HORIZONTAL distance R3-R4, bottom pair (original px)
%   out.delta12     Nx1 change in dist12 vs. frame 1 (original px)
%   out.delta34     Nx1 change in dist34 vs. frame 1 (original px)
%   out.centroids   Nx8 [R1x R1y R2x R2y R3x R3y R4x R4y] (original pixels)
%   out.confidence  Nx4 match quality per ROI (0-1; low => weak/bad track)
%   out.rects       4x4 reference ROI boxes [x y w h] (upscaled pixels)
%   out.scale       scale factor used
%   out.table       all of the above as a MATLAB table
%
% Also writes to the folder:  geltracker_results.csv, geltracker_results.mat,
% geltracker_curves.png (distance and change-in-distance vs image number), and -- if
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
    p.addParameter('IncludeReference', true, @(x)islogical(x)||ismember(x,[0 1]));
    p.parse(varargin{:});
    scaleFactor  = p.Results.ScaleFactor;
    showOverlays = logical(p.Results.ShowOverlays);
    rects        = p.Results.Rects;
    includeRef   = logical(p.Results.IncludeReference);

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
    if isempty(imgNames)
        error('geltracker_core:noframes', 'Found the reference but no load-step images.');
    end
    % Analyze EVERY image in the folder: the reference is tracked as frame 1
    % (its own baseline, zero change), then the load-step images follow.
    if includeRef
        frameNames = [{refName}, imgNames(:).'];
    else
        frameNames = imgNames(:).';
    end
    N = numel(frameNames);

    % ---------- load & upscale reference ----------
    refImg = imresize(loadGray(fullfile(folder, refName)), scaleFactor, 'lanczos3');

    % ---------- pick 4 ROIs (or reuse) ----------
    if isempty(rects)
        rects = zeros(4,4);
        f = figure('Name','Select the 4 markers on the reference'); imshow(refImg); hold on;
        for i = 1:4
            title(sprintf('Draw a box around marker %d of 4  (any order)', i));
            rects(i,:) = round(getrect);
            rectangle('Position', rects(i,:), 'EdgeColor','g', 'LineWidth',2);
        end
        pause(0.4); if isvalid(f), close(f); end
    end

    % Assign the 4 boxes to fixed positions regardless of draw order:
    %   R1 = top-left, R2 = top-right, R3 = bottom-left, R4 = bottom-right.
    % This keeps R1-R2 (top pair) and R3-R4 (bottom pair) consistent every run.
    rects = orderCorners(rects);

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

    fprintf('GelTracker: analyzing %d images (scale %dx)...\n', N, scaleFactor);
    for i = 1:N
        img = imresize(loadGray(fullfile(folder, frameNames{i})), scaleFactor, 'lanczos3');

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

        % HORIZONTAL distances only (x-separation), in original pixels.
        % Compression is measured along x, so vertical wobble of a marker does
        % not contaminate the distance.
        dist12(i) = abs(cen(2,1) - cen(1,1)) / scaleFactor;   % top pair
        dist34(i) = abs(cen(4,1) - cen(3,1)) / scaleFactor;   % bottom pair
        centroids(i,:) = reshape((cen ./ scaleFactor).', 1, 8);

        if showOverlays
            fig = figure('Visible','off'); imshow(img); hold on;
            for j = 1:4
                [tH,tW] = size(regions{j});
                rectangle('Position',[cen(j,1)-tW/2, cen(j,2)-tH/2, tW, tH], ...
                    'EdgeColor','g','LineWidth',1);
                text(cen(j,1)-tW/2, cen(j,2)-tH/2-5, sprintf('R%d',j),'Color','y');
            end
            % horizontal measurement lines (drawn at each pair's mean height)
            yTop = mean(cen(1:2,2)); yBot = mean(cen(3:4,2));
            line(cen(1:2,1), [yTop yTop], 'Color','r','LineWidth',2);
            line(cen(3:4,1), [yBot yBot], 'Color','b','LineWidth',2);
            [~,base] = fileparts(frameNames{i});
            exportgraphics(gca, fullfile(ovDir,[base '_overlay.png']), 'Resolution',150);
            close(fig);
        end

        if any(conf(i,:) < 0.5)
            fprintf('  %3d/%d  %-20s  dx12=%.2f dx34=%.2f  (LOW match: %s)\n', ...
                i, N, frameNames{i}, dist12(i), dist34(i), mat2str(round(conf(i,:),2)));
        else
            fprintf('  %3d/%d  %-20s  dx12=%.2f dx34=%.2f px\n', ...
                i, N, frameNames{i}, dist12(i), dist34(i));
        end
    end

    % ---------- change in distance (relative to the first frame) ----------
    delta12 = dist12 - dist12(1);      % + = pair moved apart, - = compressed
    delta34 = dist34 - dist34(1);

    % ---------- assemble output ----------
    out = struct();
    out.files      = frameNames(:);
    out.dist12     = dist12;           % horizontal separation, top pair (px)
    out.dist34     = dist34;           % horizontal separation, bottom pair (px)
    out.delta12    = delta12;          % change from frame 1 (px)
    out.delta34    = delta34;
    out.centroids  = centroids;
    out.confidence = conf;
    out.rects      = rects;
    out.scale      = scaleFactor;
    out.table = table((1:N).', frameNames(:), dist12, dist34, delta12, delta34, ...
        centroids(:,1),centroids(:,2),centroids(:,3),centroids(:,4), ...
        centroids(:,5),centroids(:,6),centroids(:,7),centroids(:,8), ...
        min(conf,[],2), ...
        'VariableNames', {'index','file','dx12_px','dx34_px','ddx12_px','ddx34_px', ...
        'R1x','R1y','R2x','R2y','R3x','R3y','R4x','R4y','min_match'});

    % ---------- save results ----------
    try, writetable(out.table, fullfile(folder,'geltracker_results.csv')); catch, end
    try, save(fullfile(folder,'geltracker_results.mat'), 'out'); catch, end

    % ---------- deformation plot (distance + change in distance) ----------
    try
        fig = figure('Color','w','Name','GelTracker distances','Position',[100 100 640 620]);
        ax1 = subplot(2,1,1,'Parent',fig);
        styleDistancePlot(ax1, dist12, dist34, false);
        ax2 = subplot(2,1,2,'Parent',fig);
        styleDistancePlot(ax2, delta12, delta34, true);
        exportgraphics(fig, fullfile(folder,'geltracker_curves.png'), 'Resolution',200);
    catch
    end

    fprintf('\nDone. Wrote geltracker_results.csv, geltracker_results.mat, geltracker_curves.png to:\n  %s\n', folder);
end

% =========================================================================
function rr = orderCorners(rects)
% Reorder 4 boxes [x y w h] to [top-left; top-right; bottom-left; bottom-right]
% by their centers, so R1-R4 map to fixed positions regardless of draw order.
    cx = rects(:,1) + rects(:,3)/2;
    cy = rects(:,2) + rects(:,4)/2;
    [~, ord] = sort(cy);                 % smaller y = higher up (top)
    top = ord(1:2); bot = ord(3:4);
    if cx(top(1)) <= cx(top(2)), TL = top(1); TR = top(2); else, TL = top(2); TR = top(1); end
    if cx(bot(1)) <= cx(bot(2)), BL = bot(1); BR = bot(2); else, BL = bot(2); BR = bot(1); end
    rr = rects([TL TR BL BR], :);
end

% =========================================================================
function styleDistancePlot(ax, d12, d34, isDelta)
% Plot the two horizontal measurements with the larger mean always drawn on
% top in orange and the smaller in blue, so the graph never comes out flopped.
% isDelta=true labels the axis as a change and adds a zero reference line.
    if nargin < 4, isDelta = false; end
    n = numel(d12); x = 1:n;
    cBlue = [0 0.447 0.741]; cOrange = [0.850 0.325 0.098];
    if mean(d34) >= mean(d12)
        topD = d34; topName = 'R3-R4 (bottom pair)';
        botD = d12; botName = 'R1-R2 (top pair)';
    else
        topD = d12; topName = 'R1-R2 (top pair)';
        botD = d34; botName = 'R3-R4 (bottom pair)';
    end
    hold(ax,'on');
    if isDelta
        plot(ax,[1 max(n,2)],[0 0],':','Color',[.6 .6 .6],'LineWidth',1);
    end
    hT = plot(ax, x, topD, '-o', 'Color', cOrange, 'LineWidth',1.5, 'MarkerSize',4);
    hB = plot(ax, x, botD, '-o', 'Color', cBlue,   'LineWidth',1.5, 'MarkerSize',4);
    hold(ax,'off'); grid(ax,'on'); xlim(ax,[1 max(n,2)]);
    xlabel(ax,'Image number');
    if isDelta
        ylabel(ax,'Change in distance [px]');
        title(ax,'Change in horizontal distance (vs. image 1)');
    else
        ylabel(ax,'Horizontal distance [px]');
        title(ax,'Horizontal distance across load steps');
    end
    legend(ax,[hT hB],{topName,botName},'Location','east');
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
