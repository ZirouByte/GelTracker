function GelTracker()
% GELTRACKER  Simple point-and-click GUI for standalone DIC tracking.
%
%   1) Browse to a folder that contains  reference.*  and your load-step images
%   2) Select 4 regions (R1-R4) on the reference
%   3) Run tracking  ->  see the R1-R2 and R3-R4 distance curves + a results
%      table, and CSV/MAT/PNG saved to the folder.
%
% Just run:  GelTracker
%
% Requires geltracker_core.m on the same path (it does the actual tracking).

    if exist('geltracker_core','file') ~= 2
        error('GelTracker:missing', ...
            'geltracker_core.m must be on the MATLAB path (put it in the same folder).');
    end

    % ---------- shared state ----------
    folder = ''; refName = ''; imgNames = {};
    rectsDraw = []; drawScale = NaN; lastOut = [];

    % ---------- build UI ----------
    fig = uifigure('Name','GelTracker', 'Position',[100 100 940 640]);
    G = uigridlayout(fig,[7 1]);
    G.RowHeight = {'fit','fit','fit','fit','1x','1.2x','fit'};
    G.Padding = [16 16 16 16]; G.RowSpacing = 10;

    hdr = uilabel(G, 'Text','GelTracker  —  track 4 regions across your images', ...
        'FontSize',18, 'FontWeight','bold');
    hdr.Layout.Row = 1;

    % folder row
    c1 = uigridlayout(G,[1 3]); c1.Layout.Row = 2;
    c1.ColumnWidth = {'fit','1x','fit'}; c1.Padding = [0 0 0 0]; c1.ColumnSpacing = 8;
    uilabel(c1,'Text','Data folder:');
    folderField = uieditfield(c1,'text','Editable','off','Value','(none selected)');
    uibutton(c1,'Text','Browse…','ButtonPushedFcn',@(~,~)onBrowse());

    % options row
    c2 = uigridlayout(G,[1 4]); c2.Layout.Row = 3;
    c2.ColumnWidth = {'1x','fit','fit','fit'}; c2.Padding = [0 0 0 0]; c2.ColumnSpacing = 8;
    infoLbl = uilabel(c2,'Text','Select a folder containing reference.* and the load-step images.', ...
        'FontColor',[0.3 0.3 0.3]);
    uilabel(c2,'Text','Scale factor');
    scaleSpin = uispinner(c2,'Limits',[1 6],'Value',2,'Step',1);
    ovCheck = uicheckbox(c2,'Text','Save overlay images');

    % action buttons row
    c3 = uigridlayout(G,[1 3]); c3.Layout.Row = 4;
    c3.ColumnWidth = {'fit','fit','1x'}; c3.Padding = [0 0 0 0]; c3.ColumnSpacing = 8;
    selectBtn = uibutton(c3,'Text','1)  Select 4 ROIs', 'Enable','off', ...
        'ButtonPushedFcn',@(~,~)onSelectROIs());
    runBtn = uibutton(c3,'Text','2)  Run DIC tracking', 'Enable','off', ...
        'BackgroundColor',[0.75 0.31 0.58], 'FontColor',[1 1 1], ...
        'ButtonPushedFcn',@(~,~)onRun());
    statusLbl = uilabel(c3,'Text','ROIs: not set', 'FontColor',[0.3 0.3 0.3]);

    % results plot
    ax = uiaxes(G); ax.Layout.Row = 5;
    xlabel(ax,'Image number'); ylabel(ax,'Distance [orig. px]');
    title(ax,'Tracked distances (run to populate)');

    % results table
    resTable = uitable(G); resTable.Layout.Row = 6;

    % export row
    c4 = uigridlayout(G,[1 2]); c4.Layout.Row = 7;
    c4.ColumnWidth = {'fit','1x'}; c4.Padding = [0 0 0 0];
    exportBtn = uibutton(c4,'Text','Save results as…','Enable','off', ...
        'ButtonPushedFcn',@(~,~)onExport());
    uilabel(c4,'Text','CSV/MAT/PNG are also auto-saved into the data folder on each run.', ...
        'FontColor',[0.5 0.5 0.5]);

    % ======================================================================
    function onBrowse()
        d = uigetdir(pwd,'Select the folder with reference + load-step images');
        if isequal(d,0), return; end
        folder = d; folderField.Value = d;
        [refName, imgNames] = scanFolder(folder);
        if isempty(refName)
            infoLbl.Text = 'No reference.* found in that folder (name it reference.jpg / .tif / .png).';
            selectBtn.Enable = 'off'; runBtn.Enable = 'off'; return;
        end
        if isempty(imgNames)
            infoLbl.Text = sprintf('Found %s but no load-step images.', refName);
            selectBtn.Enable = 'off'; runBtn.Enable = 'off'; return;
        end
        infoLbl.Text = sprintf('Reference: %s    |    %d load-step images found.', ...
            refName, numel(imgNames));
        selectBtn.Enable = 'on'; runBtn.Enable = 'off';
        rectsDraw = []; drawScale = NaN; statusLbl.Text = 'ROIs: not set';
    end

    function onSelectROIs()
        try
            sf = scaleSpin.Value;
            refUp = imresize(localLoadGray(fullfile(folder,refName)), sf, 'lanczos3');
            f = figure('Name','Select 4 ROIs on the reference'); imshow(refUp); hold on;
            r = zeros(4,4);
            for i = 1:4
                title(sprintf('Draw region R%d  (click-drag a box)', i));
                r(i,:) = round(getrect);
                rectangle('Position',r(i,:),'EdgeColor','g','LineWidth',2);
                text(r(i,1),r(i,2)-10,sprintf('R%d',i),'Color','g','FontWeight','bold');
            end
            pause(0.3); if isvalid(f), close(f); end
            rectsDraw = r; drawScale = sf;
            statusLbl.Text = sprintf('ROIs: set (drawn at %dx)', sf);
            runBtn.Enable = 'on';
        catch ME
            uialert(fig, ME.message, 'ROI selection failed');
        end
    end

    function onRun()
        if isempty(rectsDraw)
            uialert(fig,'Select 4 ROIs first.','No ROIs'); return;
        end
        runScale = scaleSpin.Value;
        rr = round(rectsDraw * (runScale/drawScale));   % rescale if scale changed
        dlg = uiprogressdlg(fig,'Title','Running DIC','Indeterminate','on', ...
            'Message','Tracking… per-image progress prints to the command window.');
        try
            out = geltracker_core(folder,'ScaleFactor',runScale,'Rects',rr, ...
                'ShowOverlays',ovCheck.Value);
            close(dlg);
        catch ME
            close(dlg); uialert(fig, ME.message, 'Tracking failed'); return;
        end
        lastOut = out;

        cla(ax); hold(ax,'on');
        n = numel(out.dist12);
        plot(ax,1:n,out.dist12,'-o','LineWidth',1.5);
        plot(ax,1:n,out.dist34,'-s','LineWidth',1.5);
        hold(ax,'off'); grid(ax,'on');
        xlabel(ax,'Image number'); ylabel(ax,'Distance [orig. px]');
        title(ax,'Tracked distances across load steps');
        legend(ax,{'R1-R2','R3-R4'},'Location','best');

        resTable.Data = out.table;
        exportBtn.Enable = 'on';
        statusLbl.Text = sprintf('Done: %d images. Saved to the data folder.', n);
    end

    function onExport()
        if isempty(lastOut), return; end
        [f,p] = uiputfile('*.csv','Save results as','dic_results.csv');
        if isequal(f,0), return; end
        try
            writetable(lastOut.table, fullfile(p,f));
            statusLbl.Text = ['Saved ' fullfile(p,f)];
        catch ME
            uialert(fig, ME.message, 'Save failed');
        end
    end

    % ---------- helpers ----------
    function [ref, imgs] = scanFolder(fld)
        exts = {'*.jpg','*.jpeg','*.png','*.tif','*.tiff','*.bmp'};
        files = [];
        for k = 1:numel(exts), files = [files; dir(fullfile(fld,exts{k}))]; end %#ok<AGROW>
        ref = ''; imgs = {};
        if isempty(files), return; end
        names = {files.name};
        isRef = ~cellfun('isempty', regexpi(names,'^reference\.','once'));
        if any(isRef), ref = names{find(isRef,1)}; end
        rest = names(~isRef);
        if ~isempty(rest), imgs = rest(localNatSort(rest)); end
    end

    function g = localLoadGray(fpath)
        g = imread(fpath);
        if ndims(g) > 2, g = g(:,:,1:min(3,size(g,3))); end
        if size(g,3) == 3, g = rgb2gray(g); end
        if size(g,3) > 1,  g = g(:,:,1); end
        if ~isa(g,'uint8'), g = im2uint8(g); end
    end

    function idx = localNatSort(names)
        m = numel(names); key = nan(m,1);
        for k = 1:m
            tok = regexp(names{k},'\d+','match');
            if ~isempty(tok), key(k) = str2double(tok{end}); end
        end
        if all(~isnan(key)), [~,idx] = sort(key); else, [~,idx] = sort(lower(names)); end
    end
end
