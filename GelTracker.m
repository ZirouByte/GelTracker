function GelTracker()
% GELTRACKER  Point-and-click marker tracking for hydrogel compression images.
%
%   1) Browse to a folder holding  reference.*  and your load-step images
%      (.jpg .jpeg .png .tif .tiff .bmp .pdf -- PDFs are converted for you,
%       and a multi-page PDF becomes one frame per page)
%   2) Draw a box around each of the 4 markers (any order)
%   3) Run tracking -> horizontal distances + change in distance, a results
%      table, and CSV/MAT/PNG saved into the folder
%
% Just run:  GelTracker
%
% Requires geltracker_core.m and geltracker_scan.m on the MATLAB path.

    for req = {'geltracker_core','geltracker_scan'}
        if exist(req{1},'file') ~= 2
            error('GelTracker:missing', ...
                '%s.m must be on the MATLAB path (keep it in the same folder).', req{1});
        end
    end

    % ---------- shared state ----------
    folder = ''; refPath = ''; frames = []; scanInfo = [];
    rectsDraw = []; drawScale = NaN; lastOut = [];

    % ---------- build UI ----------
    fig = uifigure('Name','GelTracker', 'Position',[100 100 960 660]);
    G = uigridlayout(fig,[7 1]);
    G.RowHeight = {'fit','fit','fit','fit','1x','1.2x','fit'};
    G.Padding = [16 16 16 16]; G.RowSpacing = 10;

    hdr = uilabel(G, 'Text','GelTracker  —  track 4 markers across your images', ...
        'FontSize',18, 'FontWeight','bold');
    hdr.Layout.Row = 1;

    % folder row
    c1 = uigridlayout(G,[1 3]); c1.Layout.Row = 2;
    c1.ColumnWidth = {'fit','1x','fit'}; c1.Padding = [0 0 0 0]; c1.ColumnSpacing = 8;
    uilabel(c1,'Text','Data folder:');
    folderField = uieditfield(c1,'text','Editable','off','Value','(none selected)');
    uibutton(c1,'Text','Browse…','ButtonPushedFcn',@(~,~)onBrowse());

    % options row
    c2 = uigridlayout(G,[1 7]); c2.Layout.Row = 3;
    c2.ColumnWidth = {'1x','fit','fit','fit','fit','fit','fit'};
    c2.Padding = [0 0 0 0]; c2.ColumnSpacing = 8;
    infoLbl = uilabel(c2, ...
        'Text','Select a folder containing reference.* and the load-step images (PDF ok).', ...
        'FontColor',[0.3 0.3 0.3]);
    uilabel(c2,'Text','Scale');
    scaleSpin = uispinner(c2,'Limits',[1 6],'Value',2,'Step',1);
    uilabel(c2,'Text','PDF dpi');
    dpiSpin = uispinner(c2,'Limits',[72 1200],'Value',300,'Step',50);
    ovCheck = uicheckbox(c2,'Text','Save overlays');
    showDelta = uicheckbox(c2,'Text','Plot change', ...
        'ValueChangedFcn',@(~,~)replot());

    % action row
    c3 = uigridlayout(G,[1 3]); c3.Layout.Row = 4;
    c3.ColumnWidth = {'fit','fit','1x'}; c3.Padding = [0 0 0 0]; c3.ColumnSpacing = 8;
    selectBtn = uibutton(c3,'Text','1)  Select 4 markers', 'Enable','off', ...
        'ButtonPushedFcn',@(~,~)onSelectROIs());
    runBtn = uibutton(c3,'Text','2)  Run tracking', 'Enable','off', ...
        'BackgroundColor',[0.75 0.31 0.58], 'FontColor',[1 1 1], ...
        'ButtonPushedFcn',@(~,~)onRun());
    statusLbl = uilabel(c3,'Text','Markers: not set', 'FontColor',[0.3 0.3 0.3]);

    % results plot
    ax = uiaxes(G); ax.Layout.Row = 5;
    xlabel(ax,'Image number'); ylabel(ax,'Horizontal distance [px]');
    title(ax,'Run tracking to populate');

    % results table
    resTable = uitable(G); resTable.Layout.Row = 6;

    % export row
    c4 = uigridlayout(G,[1 2]); c4.Layout.Row = 7;
    c4.ColumnWidth = {'fit','1x'}; c4.Padding = [0 0 0 0];
    exportBtn = uibutton(c4,'Text','Save results as…','Enable','off', ...
        'ButtonPushedFcn',@(~,~)onExport());
    uilabel(c4, ...
        'Text','CSV/MAT/PNG are also auto-saved into the data folder on each run.', ...
        'FontColor',[0.5 0.5 0.5]);

    % ======================================================================
    function onBrowse()
        d = uigetdir(pwd,'Select the folder with reference + load-step images');
        if isequal(d,0), return; end
        folder = d; folderField.Value = d;
        selectBtn.Enable = 'off'; runBtn.Enable = 'off';
        rectsDraw = []; drawScale = NaN; statusLbl.Text = 'Markers: not set';

        dlg = uiprogressdlg(fig,'Title','Scanning folder','Indeterminate','on', ...
            'Message','Looking for images (converting any PDFs)…');
        try
            [frames, refPath, scanInfo] = geltracker_scan(folder, dpiSpin.Value, true);
            close(dlg);
        catch ME
            close(dlg);
            infoLbl.Text = ME.message;
            uialert(fig, ME.message, 'Cannot read this folder');
            return;
        end

        msg = sprintf('Reference: %s    |    %d images will be analyzed.', ...
            scanInfo.refName, numel(frames));
        if scanInfo.pdfCount > 0
            msg = sprintf('%s  (%d PDF page(s) converted via %s)', ...
                msg, scanInfo.pageCount, scanInfo.tool);
        end
        if ~isempty(scanInfo.message)
            msg = sprintf('%s  —  %s', msg, scanInfo.message);
        end
        infoLbl.Text = msg;
        selectBtn.Enable = 'on';
    end

    function onSelectROIs()
        try
            sf = scaleSpin.Value;
            refUp = imresize(localLoadGray(refPath), sf, 'lanczos3');
            f = figure('Name','Select the 4 markers on the reference');
            imshow(refUp); hold on;
            r = zeros(4,4);
            for i = 1:4
                title(sprintf('Draw a box around marker %d of 4  (any order)', i));
                r(i,:) = round(getrect);
                rectangle('Position',r(i,:),'EdgeColor','g','LineWidth',2);
            end
            pause(0.3); if isvalid(f), close(f); end
            rectsDraw = localOrderCorners(r); drawScale = sf;   % TL,TR,BL,BR
            statusLbl.Text = sprintf('Markers: set (drawn at %dx, assigned by position)', sf);
            runBtn.Enable = 'on';
        catch ME
            uialert(fig, ME.message, 'Marker selection failed');
        end
    end

    function onRun()
        if isempty(rectsDraw)
            uialert(fig,'Select the 4 markers first.','No markers'); return;
        end
        runScale = scaleSpin.Value;
        rr = round(rectsDraw * (runScale/drawScale));   % rescale if scale changed
        dlg = uiprogressdlg(fig,'Title','Running GelTracker','Indeterminate','on', ...
            'Message','Tracking… per-image progress prints to the command window.');
        try
            out = geltracker_core(folder, 'ScaleFactor',runScale, 'Rects',rr, ...
                'ShowOverlays',ovCheck.Value, 'PDFDPI',dpiSpin.Value);
            close(dlg);
        catch ME
            close(dlg); uialert(fig, ME.message, 'Tracking failed'); return;
        end
        lastOut = out;
        replot();
        resTable.Data = out.table;
        exportBtn.Enable = 'on';
        if isfield(out,'savedIn') && ~strcmpi(out.savedIn, folder)
            statusLbl.Text = sprintf('Done: %d images. Folder was read-only — results saved to %s', ...
                numel(out.dist12), out.savedIn);
        else
            statusLbl.Text = sprintf('Done: analyzed %d images. Saved to the data folder.', ...
                numel(out.dist12));
        end
    end

    function replot()
        if isempty(lastOut), return; end
        out = lastOut;
        cla(ax);
        n = numel(out.dist12); x = 1:n;
        cBlue = [0 0.447 0.741]; cOrange = [0.850 0.325 0.098];
        if showDelta.Value
            d12 = out.delta12; d34 = out.delta34;
            ylab = 'Change in distance [px]';
            ttl  = 'Change in horizontal distance (vs. image 1)';
        else
            d12 = out.dist12;  d34 = out.dist34;
            ylab = 'Horizontal distance [px]';
            ttl  = 'Horizontal distance across load steps';
        end
        if mean(d34) >= mean(d12)
            topD = d34; topName = 'R3-R4 (bottom pair)';
            botD = d12; botName = 'R1-R2 (top pair)';
        else
            topD = d12; topName = 'R1-R2 (top pair)';
            botD = d34; botName = 'R3-R4 (bottom pair)';
        end
        hold(ax,'on');
        if showDelta.Value
            plot(ax,[1 max(n,2)],[0 0],':','Color',[.6 .6 .6],'LineWidth',1);
        end
        hT = plot(ax,x,topD,'-o','Color',cOrange,'LineWidth',1.5,'MarkerSize',4);
        hB = plot(ax,x,botD,'-o','Color',cBlue,'LineWidth',1.5,'MarkerSize',4);
        hold(ax,'off'); grid(ax,'on'); xlim(ax,[1 max(n,2)]);
        xlabel(ax,'Image number'); ylabel(ax,ylab); title(ax,ttl);
        legend(ax,[hT hB],{topName,botName},'Location','east');
    end

    function onExport()
        if isempty(lastOut), return; end
        [f,p] = uiputfile('*.csv','Save results as','geltracker_results.csv');
        if isequal(f,0), return; end
        try
            writetable(lastOut.table, fullfile(p,f));
            statusLbl.Text = ['Saved ' fullfile(p,f)];
        catch ME
            uialert(fig, ME.message, 'Save failed');
        end
    end

    % ---------- helpers ----------
    function g = localLoadGray(fpath)
        g = imread(fpath);
        if ndims(g) > 2, g = g(:,:,1:min(3,size(g,3))); end
        if size(g,3) == 3, g = rgb2gray(g); end
        if size(g,3) > 1,  g = g(:,:,1); end
        if ~isa(g,'uint8'), g = im2uint8(g); end
    end

    function rr = localOrderCorners(rects)
        % Reorder 4 boxes to [top-left; top-right; bottom-left; bottom-right].
        cx = rects(:,1) + rects(:,3)/2;
        cy = rects(:,2) + rects(:,4)/2;
        [~, ord] = sort(cy); top = ord(1:2); bot = ord(3:4);
        if cx(top(1)) <= cx(top(2)), TL=top(1); TR=top(2); else, TL=top(2); TR=top(1); end
        if cx(bot(1)) <= cx(bot(2)), BL=bot(1); BR=bot(2); else, BL=bot(2); BR=bot(1); end
        rr = rects([TL TR BL BR], :);
    end
end
